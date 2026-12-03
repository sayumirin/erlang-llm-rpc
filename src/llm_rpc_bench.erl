%% The experiments behind the README. Run with scripts/bench.sh [quick|full].
%% "full" writes results/; "quick" is a smoke run for CI and writes
%% _build/bench_quick/. Needs a distributed node (erl -sname ...) for the
%% peer nodes of E1.
-module(llm_rpc_bench).

-export([main/1]).

-define(LAYERS, 28). % as many layers as Llama-3.2-3B
-define(DIM, 64).
-define(SEED, 2026).

-spec main(quick | full) -> ok.
main(Size) ->
    ok = logger:set_primary_config(level, critical),
    {ok, _} = application:ensure_all_started(llm_rpc),
    P = params(Size),
    ok = filelib:ensure_dir(filename:join(maps:get(dir, P), "x")),
    write_env(P),
    e1_scaling(P),
    e2_concurrency(P),
    e3_uneven_split(P),
    e4_faults(P),
    ok.

params(quick) ->
    #{dir => "_build/bench_quick", steps => 20, repeats => 1, fault_steps => 100,
      fault_repeats => 1, servers => [1, 2, 4], sessions => [1, 4], peers => 4};
params(full) ->
    #{dir => "results", steps => 300, repeats => 9, fault_steps => 1000,
      fault_repeats => 5, servers => [1, 2, 4, 8], sessions => [1, 2, 4, 8, 16], peers => 8}.

%% The model, its first input and the single-process outputs for T steps.
setup(T) ->
    M = llm_rpc_model:new(?LAYERS, ?DIM, ?SEED),
    X0 = llm_rpc_model:input(M),
    {M, X0, llm_rpc_model:reference(M, X0, T)}.

%% E1: one request at a time. Does a step get faster with more servers,
%% with servers in this VM and with each server on its own node (TCP)?
e1_scaling(P = #{servers := Ns, peers := NPeers, steps := T, repeats := R}) ->
    {M, X0, Ref} = setup(T),
    Peers = [start_peer() || _ <- lists:seq(1, NPeers)],
    PeerNodes = [Node || {_, Node} <- Peers],
    Configs = [{Placement, Mode, N} || Placement <- [local, nodes], Mode <- [relay, direct], N <- Ns],
    Run = fun({Placement, Mode, N}) ->
        Nodes = case Placement of
            local -> lists:duplicate(N, node());
            nodes -> lists:sublist(PeerNodes, N)
        end,
        rate(#{model => M, weights => lists:duplicate(N, 1), nodes => Nodes, mode => Mode},
             X0, Ref, 1, T)
    end,
    Results = rounds(R, Configs, Run),
    lists:foreach(fun({Pid, _}) -> peer:stop(Pid) end, Peers),
    write_csv(P, "e1_scaling.csv",
              [placement, servers, mode, messages_per_step, steps_per_s],
              [[Placement, N, Mode, messages_per_step(Mode, N), median(Rates)]
               || {{Placement, Mode, N}, Rates} <- Results]).

%% E2: several requests at once on 4 servers. Each server works on a
%% different request at the same time, like stages of a pipeline.
e2_concurrency(P = #{sessions := Ks, steps := T, repeats := R}) ->
    {M, X0, Ref} = setup(T),
    Configs = [{Mode, K} || Mode <- [relay, direct], K <- Ks],
    Run = fun({Mode, K}) ->
        rate(#{model => M, weights => [1, 1, 1, 1], mode => Mode}, X0, Ref, K, T)
    end,
    write_csv(P, "e2_concurrency.csv", [mode, sessions, steps_per_s],
              [[Mode, K, median(Rates)] || {{Mode, K}, Rates} <- rounds(R, Configs, Run)]).

%% E3: server 4 is twice as slow. Equal split vs. a split proportional to
%% speed (what --tensor-split is for).
e3_uneven_split(P = #{steps := T, repeats := R}) ->
    {M, X0, Ref} = setup(T),
    Configs = [{Name, Weights, K} || {Name, Weights} <- [{equal, [1, 1, 1, 1]},
                                                         {proportional, [1, 1, 1, 0.5]}],
                                     K <- [1, 8]],
    Run = fun({_, Weights, K}) ->
        rate(#{model => M, weights => Weights, slowdown => #{4 => 2}}, X0, Ref, K, T)
    end,
    write_csv(P, "e3_uneven_split.csv", [split, layers_per_server, sessions, steps_per_s],
              [[Name, layers_string(Weights), K, median(Rates)]
               || {{Name, Weights, K}, Rates} <- rounds(R, Configs, Run)]).

%% E4: every request has a chance of crashing its server. Is the output
%% still exact, and what does recovery cost? Restarts and retries are
%% averaged over the rounds; the rate is the median.
e4_faults(P = #{fault_steps := T, fault_repeats := R}) ->
    {M, X0, Ref} = setup(T),
    Configs = [{Mode, Prob} || Mode <- [relay, direct], Prob <- [0.0, 0.01, 0.05, 0.1]],
    Run = fun({Mode, Prob}) ->
        C = llm_rpc:start_cluster(#{model => M, weights => [1, 1, 1, 1], mode => Mode,
                                    crash_prob => Prob}),
        try faulty_run(C, X0, Ref, T) after llm_rpc:stop_cluster(C) end
    end,
    Rows = [[Mode, Prob, T,
             round(lists:sum([S || {_, S, _, _} <- Runs]) / R),
             round(lists:sum([Re || {_, _, Re, _} <- Runs]) / R),
             lists:all(fun({_, _, _, E}) -> E end, Runs),
             median([Rate || {Rate, _, _, _} <- Runs])]
            || {{Mode, Prob}, Runs} <- rounds(R, Configs, Run)],
    write_csv(P, "e4_faults.csv",
              [mode, crash_prob, steps, restarts, retried_requests, exact_output, steps_per_s], Rows).

faulty_run(C, X0, Ref, T) ->
    Starts0 = llm_rpc:server_starts(),
    T0 = erlang:monotonic_time(microsecond),
    {Out, #{retries := Retries}} = llm_rpc:generate(C, X0, T),
    Us = erlang:monotonic_time(microsecond) - T0,
    {T * 1.0e6 / Us, llm_rpc:server_starts() - Starts0, Retries, Out =:= Ref}.

%% Measurement

%% Run every configuration once per round, for R rounds, so that a slow
%% spell of the machine hits all configurations alike. Returns
%% [{Config, [Measurement]}] in the order of Configs.
rounds(R, Configs, Run) ->
    PerRound = [[Run(Cfg) || Cfg <- Configs] || _ <- lists:seq(1, R)],
    [{Cfg, [lists:nth(I, Round) || Round <- PerRound]}
     || {I, Cfg} <- lists:enumerate(Configs)].

%% Start a cluster, then measure total steps per second of K concurrent
%% requests of T steps each. Every request's output is checked against the
%% single-process outputs Ref.
rate(Opts, X0, Ref, K, T) ->
    C = llm_rpc:start_cluster(Opts),
    try
        _ = llm_rpc:generate(C, X0, 2), % warm-up
        Parent = self(),
        T0 = erlang:monotonic_time(microsecond),
        Pids = [spawn_link(fun() ->
                    {Out, _} = llm_rpc:generate(C, X0, T),
                    Parent ! {self(), Out}
                end) || _ <- lists:seq(1, K)],
        Outs = [receive {Pid, Out} -> Out end || Pid <- Pids],
        Us = erlang:monotonic_time(microsecond) - T0,
        true = lists:all(fun(Out) -> Out =:= Ref end, Outs),
        K * T * 1.0e6 / Us
    after
        llm_rpc:stop_cluster(C)
    end.

median(Xs) ->
    lists:nth((length(Xs) + 1) div 2, lists:sort(Xs)).

messages_per_step(relay, N) -> 2 * N;
messages_per_step(direct, N) -> N + 1.

layers_string(Weights) ->
    Sizes = [Last - First + 1 || {First, Last} <- llm_rpc_split:ranges(?LAYERS, Weights)],
    lists:join("+", [integer_to_list(S) || S <- Sizes]).

start_peer() ->
    Ebin = filename:dirname(code:which(llm_rpc)),
    {ok, Pid, Node} = peer:start(#{name => peer:random_name(llm_rpc_bench), args => ["-pa", Ebin]}),
    {ok, _} = erpc:call(Node, application, ensure_all_started, [llm_rpc]),
    ok = erpc:call(Node, logger, set_primary_config, [level, critical]),
    {Pid, Node}.

%% Output

write_env(#{dir := Dir}) ->
    Text = io_lib:format(
        "otp_release: ~s~nschedulers_online: ~p~nlogical_processors: ~p~n"
        "model: ~p layers, dim ~p, seed ~p~n",
        [erlang:system_info(otp_release), erlang:system_info(schedulers_online),
         erlang:system_info(logical_processors), ?LAYERS, ?DIM, ?SEED]),
    ok = file:write_file(filename:join(Dir, "env.txt"), Text).

write_csv(#{dir := Dir}, File, Header, Rows) ->
    Lines = [lists:join(",", [cell(C) || C <- Row]) || Row <- [Header | Rows]],
    Path = filename:join(Dir, File),
    ok = file:write_file(Path, [lists:join("\n", Lines), "\n"]),
    io:format("~s~n~s~n", [Path, lists:join("\n", Lines)]).

cell(X) when is_float(X) -> io_lib:format("~.2f", [X]);
cell(X) when is_integer(X) -> integer_to_list(X);
cell(X) when is_atom(X) -> atom_to_list(X);
cell(X) -> X.
