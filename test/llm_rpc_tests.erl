-module(llm_rpc_tests).

-include_lib("eunit/include/eunit.hrl").

%% Pure functions

split_follows_weights_test() ->
    ?assertEqual([{1, 7}, {8, 14}, {15, 21}, {22, 28}], llm_rpc_split:ranges(28, [1, 1, 1, 1])),
    %% A server half as fast gets half the layers.
    ?assertEqual([{1, 8}, {9, 16}, {17, 24}, {25, 28}], llm_rpc_split:ranges(28, [1, 1, 1, 0.5])),
    %% A tiny weight can round down to an empty range.
    ?assertEqual([{1, 4}, {5, 4}], llm_rpc_split:ranges(4, [1, 0.01])).

layers_are_rebuilt_identically_test() ->
    M = llm_rpc_model:new(4, 8, 42),
    ?assertEqual(llm_rpc_model:layer(M, 3), llm_rpc_model:layer(M, 3)),
    ?assertNotEqual(llm_rpc_model:layer(M, 3), llm_rpc_model:layer(M, 4)).

rms_norm_gives_unit_rms_test() ->
    Y = llm_rpc_model:rms_norm([3.0, -4.0, 12.0, 0.5]),
    Rms = math:sqrt(lists:sum([V * V || V <- Y]) / 4),
    ?assert(abs(Rms - 1.0) < 1.0e-6).

%% Clusters on this node

cluster_test_() ->
    {setup, fun start_app/0, fun stop_app/1, [
        {"relay output equals the single-process reference", fun relay_matches_reference/0},
        {"direct output equals the single-process reference", fun direct_matches_reference/0},
        {"a slower server changes nothing but time", fun slowdown_keeps_output/0},
        {"relay survives a killed server", fun() -> survives_kill(relay) end},
        {"direct survives a killed server", fun() -> survives_kill(direct) end}
    ]}.

start_app() ->
    {ok, Apps} = application:ensure_all_started(llm_rpc),
    logger:set_primary_config(level, critical),
    Apps.

stop_app(Apps) ->
    lists:foreach(fun application:stop/1, lists:reverse(Apps)),
    logger:set_primary_config(level, notice).

model() -> llm_rpc_model:new(12, 16, 7).

run(Opts, T) ->
    M = model(),
    C = llm_rpc:start_cluster(Opts#{model => M}),
    try
        {Out, _Stats} = llm_rpc:generate(C, llm_rpc_model:input(M), T),
        Out
    after
        llm_rpc:stop_cluster(C)
    end.

reference(T) ->
    M = model(),
    llm_rpc_model:reference(M, llm_rpc_model:input(M), T).

relay_matches_reference() ->
    ?assertEqual(reference(20), run(#{weights => [1, 2, 1], mode => relay}, 20)).

direct_matches_reference() ->
    ?assertEqual(reference(20), run(#{weights => [1, 2, 1], mode => direct}, 20)).

slowdown_keeps_output() ->
    ?assertEqual(reference(5), run(#{weights => [1, 1], slowdown => #{2 => 3}}, 5)).

%% Kill server 2 every 5 ms while 3000 steps run; the output must still
%% match the reference exactly, and the supervisor must have restarted it.
survives_kill(Mode) ->
    M = model(),
    C = llm_rpc:start_cluster(#{model => M, weights => [1, 1, 1], mode => Mode}),
    Starts0 = llm_rpc:server_starts(),
    Killer = spawn_link(fun() -> kill_loop(llm_rpc_server:name(2)) end),
    {Out, #{retries := Retries}} = llm_rpc:generate(C, llm_rpc_model:input(M), 3000),
    unlink(Killer),
    exit(Killer, kill),
    llm_rpc:stop_cluster(C),
    ?assertEqual(reference(3000), Out),
    ?assert(llm_rpc:server_starts() > Starts0),
    ?assert(Retries > 0).

kill_loop(Name) ->
    timer:sleep(5),
    case whereis(Name) of
        undefined -> ok;
        Pid -> exit(Pid, kill)
    end,
    kill_loop(Name).
