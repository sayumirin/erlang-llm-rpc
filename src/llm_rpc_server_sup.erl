%% Supervises the servers on this node. one_for_one: when a server
%% crashes, only that server is restarted, with the same spec, so it
%% reloads the same layers and registers under the same name.
-module(llm_rpc_server_sup).
-behaviour(supervisor).

-export([start_link/0, start_server/1, stop_server/1]).
-export([init/1]).

start_link() ->
    supervisor:start_link({local, ?MODULE}, ?MODULE, []).

-spec start_server(llm_rpc_server:spec()) -> supervisor:startchild_ret().
start_server(Spec = #{id := Id}) ->
    supervisor:start_child(?MODULE, #{
        id => Id,
        start => {llm_rpc_server, start_link, [Spec]},
        restart => permanent,
        shutdown => 1000,
        type => worker
    }).

-spec stop_server(pos_integer()) -> ok | {error, not_found}.
stop_server(Id) ->
    _ = supervisor:terminate_child(?MODULE, Id),
    supervisor:delete_child(?MODULE, Id).

init([]) ->
    {ok, Intensity} = application:get_env(llm_rpc, restart_intensity),
    {ok, Period} = application:get_env(llm_rpc, restart_period),
    {ok, {#{strategy => one_for_one, intensity => Intensity, period => Period}, []}}.
