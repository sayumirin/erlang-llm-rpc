-module(prop_llm_rpc).

-include_lib("proper/include/proper.hrl").

%% The split covers layers 1..L without gaps or overlaps, and no server's
%% share is more than one layer away from its exact proportion.
prop_split_covers_all_layers() ->
    ?FORALL({L, Weights}, {range(1, 64), weights()},
        begin
            Ranges = llm_rpc_split:ranges(L, Weights),
            Total = lists:sum(Weights),
            length(Ranges) =:= length(Weights)
                andalso contiguous(Ranges, 1, L)
                andalso lists:all(
                    fun({{First, Last}, W}) -> abs((Last - First + 1) - L * W / Total) =< 1.0 + 1.0e-9 end,
                    lists:zip(Ranges, Weights))
        end).

%% For any model, split and mode, the cluster's output is bit-identical to
%% running all layers in one process.
prop_cluster_matches_reference() ->
    ?SETUP(fun setup/0,
        ?FORALL(Case, cluster_case(), run(Case, 0.0))).

%% Same, while every request has a 20% chance of crashing its server.
prop_cluster_survives_crashes() ->
    ?SETUP(fun setup/0,
        ?FORALL(Case, cluster_case(), run(Case, 0.2))).

%% Generators

weights() ->
    ?LET(N, range(1, 8), vector(N, oneof([range(1, 10), float(0.1, 10.0)]))).

cluster_case() ->
    {range(1, 10),                                    % layers
     range(1, 12),                                    % dim
     range(0, 1000000),                               % seed
     ?LET(N, range(1, 6), vector(N, range(1, 4))),    % split weights
     oneof([relay, direct]),
     range(1, 6)}.                                    % steps

%% Helpers

setup() ->
    {ok, Apps} = application:ensure_all_started(llm_rpc),
    ok = logger:set_primary_config(level, critical),
    fun() ->
        lists:foreach(fun application:stop/1, lists:reverse(Apps)),
        ok = logger:set_primary_config(level, notice)
    end.

run({L, Dim, Seed, Weights, Mode, T}, CrashProb) ->
    M = llm_rpc_model:new(L, Dim, Seed),
    X0 = llm_rpc_model:input(M),
    C = llm_rpc:start_cluster(#{model => M, weights => Weights, mode => Mode, crash_prob => CrashProb}),
    {Out, _Stats} =
        try llm_rpc:generate(C, X0, T)
        after llm_rpc:stop_cluster(C)
        end,
    Out =:= llm_rpc_model:reference(M, X0, T).

contiguous([{First, Last} | Rest], First, L) when Last >= First - 1 ->
    contiguous(Rest, Last + 1, L);
contiguous([], Next, L) ->
    Next =:= L + 1;
contiguous(_, _, _) ->
    false.
