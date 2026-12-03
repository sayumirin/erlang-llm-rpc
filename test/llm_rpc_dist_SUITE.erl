%% Servers on separate Erlang nodes, so activations travel over TCP between
%% nodes, as between llama-cli and ggml-rpc-server hosts.
-module(llm_rpc_dist_SUITE).

-include_lib("common_test/include/ct.hrl").
-include_lib("stdlib/include/assert.hrl").

-export([all/0, init_per_suite/1, end_per_suite/1]).
-export([relay_matches_reference/1, direct_matches_reference/1,
         relay_survives_remote_kills/1, direct_survives_remote_kills/1]).

all() ->
    [relay_matches_reference, direct_matches_reference,
     relay_survives_remote_kills, direct_survives_remote_kills].

init_per_suite(Config) ->
    ok = ensure_distributed(),
    {ok, _} = application:ensure_all_started(llm_rpc),
    ok = logger:set_primary_config(level, critical),
    Peers = [start_peer() || _ <- lists:seq(1, 3)],
    [{peers, Peers} | Config].

end_per_suite(Config) ->
    lists:foreach(fun({Pid, _Node}) -> peer:stop(Pid) end, ?config(peers, Config)),
    ok = application:stop(llm_rpc),
    ok = logger:set_primary_config(level, notice).

relay_matches_reference(Config) ->
    matches_reference(relay, Config).

direct_matches_reference(Config) ->
    matches_reference(direct, Config).

relay_survives_remote_kills(Config) ->
    survives_remote_kills(relay, Config).

direct_survives_remote_kills(Config) ->
    survives_remote_kills(direct, Config).

%% Helpers

model() -> llm_rpc_model:new(12, 16, 11).

matches_reference(Mode, Config) ->
    M = model(),
    X0 = llm_rpc_model:input(M),
    C = llm_rpc:start_cluster(#{model => M, weights => [1, 2, 1], nodes => nodes_of(Config), mode => Mode}),
    {Out, _} = llm_rpc:generate(C, X0, 50),
    llm_rpc:stop_cluster(C),
    ?assertEqual(llm_rpc_model:reference(M, X0, 50), Out).

%% Kill server 2 on its remote node every 10 ms while 1000 steps run.
survives_remote_kills(Mode, Config) ->
    M = model(),
    X0 = llm_rpc_model:input(M),
    Nodes = [_, Node2, _] = nodes_of(Config),
    C = llm_rpc:start_cluster(#{model => M, weights => [1, 1, 1], nodes => Nodes, mode => Mode}),
    Starts0 = erpc:call(Node2, llm_rpc, server_starts, []),
    Killer = spawn_link(fun() -> kill_loop(Node2, llm_rpc_server:name(2)) end),
    {Out, #{retries := Retries}} = llm_rpc:generate(C, X0, 1000),
    unlink(Killer),
    exit(Killer, kill),
    Restarts = erpc:call(Node2, llm_rpc, server_starts, []) - Starts0,
    llm_rpc:stop_cluster(C),
    ct:pal("~p: ~p restarts of the remote server, ~p retried requests", [Mode, Restarts, Retries]),
    ?assertEqual(llm_rpc_model:reference(M, X0, 1000), Out),
    ?assert(Restarts > 0).

kill_loop(Node, Name) ->
    timer:sleep(10),
    case erpc:call(Node, erlang, whereis, [Name]) of
        undefined -> ok;
        Pid -> exit(Pid, kill)
    end,
    kill_loop(Node, Name).

nodes_of(Config) ->
    [Node || {_Pid, Node} <- ?config(peers, Config)].

ensure_distributed() ->
    case node() of
        nonode@nohost ->
            _ = os:cmd("epmd -daemon"),
            {ok, _} = net_kernel:start(llm_rpc_ct, #{name_domain => shortnames}),
            ok;
        _ ->
            ok
    end.

start_peer() ->
    Ebin = filename:dirname(code:which(llm_rpc)),
    %% peer:start, not start_link: the peers must outlive this init process.
    {ok, Pid, Node} = peer:start(#{name => peer:random_name(llm_rpc_peer), args => ["-pa", Ebin]}),
    {ok, _} = erpc:call(Node, application, ensure_all_started, [llm_rpc]),
    ok = erpc:call(Node, logger, set_primary_config, [level, critical]),
    {Pid, Node}.
