%% Top supervisor. Its only child is the supervisor of the servers.
-module(llm_rpc_sup).
-behaviour(supervisor).

-export([start_link/0]).
-export([init/1]).

start_link() ->
    supervisor:start_link({local, ?MODULE}, ?MODULE, []).

init([]) ->
    SupFlags = #{strategy => one_for_one, intensity => 1, period => 5},
    Children = [
        #{id => llm_rpc_server_sup,
          start => {llm_rpc_server_sup, start_link, []},
          type => supervisor}
    ],
    {ok, {SupFlags, Children}}.
