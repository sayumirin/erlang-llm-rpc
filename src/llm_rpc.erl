%% The host side, like llama-cli with --rpc in llama.cpp: it splits the
%% layers across servers, then runs each decoding step through them.
%%
%% Two ways to move the activations between servers:
%%
%%   relay  (default, what llama.cpp's RPC backend does) - the host sends
%%          the activation to a server, gets the result back and sends it
%%          to the next server. llama.cpp logs this as "src and dst are on
%%          different servers, falling back to a host copy".
%%   direct - each server sends its result straight to the next server.
%%
%% Where llama.cpp aborts when a server crashes ("Remote RPC server crashed
%% or returned malformed response"), the host here waits for the server's
%% supervisor to restart it and sends the request again.
-module(llm_rpc).

-export([start_cluster/1, stop_cluster/1, generate/3, server_starts/0]).

-export_type([cluster/0, mode/0]).

-type mode() :: relay | direct.
-type addr() :: {atom(), node()}.
-type range() :: {pos_integer(), non_neg_integer()}.
-type cluster() :: #{
    mode := mode(),
    servers := [{pos_integer(), addr(), range()}],
    route := [addr()]
}.

-define(CALL_TIMEOUT, 5000).
-define(MAX_RETRIES, 40).

%% Options:
%%   model      - llm_rpc_model:model()
%%   weights    - one split weight per server, like --tensor-split
%%   nodes      - the node of each server (default: all on this node)
%%   mode       - relay (default) | direct
%%   slowdown   - #{ServerId => K}: server ServerId is K times slower
%%   crash_prob - chance that a server crashes on each request
-spec start_cluster(map()) -> cluster().
start_cluster(Opts = #{model := Model = #{layers := L}, weights := Weights}) ->
    N = length(Weights),
    Nodes = maps:get(nodes, Opts, lists:duplicate(N, node())),
    Slowdown = maps:get(slowdown, Opts, #{}),
    CrashProb = maps:get(crash_prob, Opts, 0.0),
    Ranges = llm_rpc_split:ranges(L, Weights),
    Start = fun({Id, Node, Range}) ->
        Spec = #{id => Id, model => Model, range => Range,
                 slowdown => maps:get(Id, Slowdown, 1), crash_prob => CrashProb},
        {ok, _} = erpc:call(Node, llm_rpc_server_sup, start_server, [Spec]),
        {Id, {llm_rpc_server:name(Id), Node}, Range}
    end,
    Servers = lists:map(Start, lists:zip3(lists:seq(1, N), Nodes, Ranges)),
    #{mode => maps:get(mode, Opts, relay),
      servers => Servers,
      route => [Addr || {_, Addr, {First, Last}} <- Servers, First =< Last]}.

-spec stop_cluster(cluster()) -> ok.
stop_cluster(#{servers := Servers}) ->
    lists:foreach(
        fun({Id, {_, Node}, _}) -> ok = erpc:call(Node, llm_rpc_server_sup, stop_server, [Id]) end,
        Servers).

%% Run T decoding steps from X0. Returns the outputs and how many requests
%% had to be sent again.
-spec generate(cluster(), llm_rpc_model:vec(), non_neg_integer()) ->
    {[llm_rpc_model:vec()], #{retries := non_neg_integer()}}.
generate(#{mode := Mode, route := Route}, X0, T) ->
    Step = case Mode of
        relay -> fun(X, Retries) -> relay(Route, X, Retries) end;
        direct -> fun(X, Retries) -> direct(Route, X, Retries, 0) end
    end,
    {Out, Retries} = llm_rpc_model:generate(Step, X0, T, 0),
    {Out, #{retries => Retries}}.

%% Server starts on this node since the application started, restarts included.
-spec server_starts() -> non_neg_integer().
server_starts() ->
    counters:get(persistent_term:get({llm_rpc, starts}), 1).

%% Internal

relay(Route, X, Retries) ->
    lists:foldl(fun(Addr, {Xi, R}) -> call_stage(Addr, Xi, R, 0) end, {X, Retries}, Route).

%% The host still holds this stage's input, so after a crash only this
%% stage runs again.
call_stage(Addr, X, Retries, Attempt) ->
    try
        {gen_server:call(Addr, {compute, X}, ?CALL_TIMEOUT), Retries}
    catch
        exit:_ when Attempt < ?MAX_RETRIES ->
            backoff(Attempt),
            call_stage(Addr, X, Retries + 1, Attempt + 1)
    end.

%% Only the last server replies, so the host never sees the intermediate
%% results. It monitors every server on the route; if any of them goes
%% down, the whole step runs again from the first server.
direct(Route = [First | Rest], X, Retries, Attempt) ->
    %% Replies come back through an alias. Once the alias is removed, a late
    %% reply from a failed attempt is dropped instead of filling the mailbox.
    Alias = erlang:alias([reply]),
    Monitors = [erlang:monitor(process, Addr, [{tag, {down, Alias}}]) || Addr <- Route],
    gen_server:cast(First, {forward, Alias, X, Rest}),
    Result = receive
        {Alias, Y0} -> {ok, Y0};
        {{down, Alias}, _Ref, process, _Who, _Why} -> failed
    after ?CALL_TIMEOUT -> failed
    end,
    _ = erlang:unalias(Alias),
    lists:foreach(fun(M) -> erlang:demonitor(M, [flush]) end, Monitors),
    case Result of
        {ok, Y} ->
            {Y, Retries};
        failed when Attempt < ?MAX_RETRIES ->
            backoff(Attempt),
            direct(Route, X, Retries + 1, Attempt + 1)
    end.

%% Wait 1, 2, 4 ... ms (at most 50 ms) for the supervisor to restart the server.
backoff(Attempt) ->
    timer:sleep(min(1 bsl Attempt, 50)).
