-module(llm_rpc_app).
-behaviour(application).

-export([start/2, stop/1]).

start(_Type, _Args) ->
    %% Counts server starts, restarts included. It lives outside the
    %% servers so that it survives their crashes.
    persistent_term:put({llm_rpc, starts}, counters:new(1, [])),
    llm_rpc_sup:start_link().

stop(_State) ->
    ok.
