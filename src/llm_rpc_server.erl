%% One server holds a contiguous range of layers, like one ggml-rpc-server
%% in llama.cpp. It answers two kinds of request:
%%
%%   {compute, X}                    relay mode: run my layers, reply to the host
%%   {forward, ReplyTo, X, Route}    direct mode: run my layers, pass the result
%%                                   to the next server, the last one replies
%%
%% For experiments a server can be made K times slower, or made to crash
%% on a request with some probability. It has no error handling of its own:
%% if it crashes, its supervisor restarts it.
-module(llm_rpc_server).
-behaviour(gen_server).

-export([start_link/1, name/1]).
-export([init/1, handle_call/3, handle_cast/2]).

-export_type([spec/0]).

-type spec() :: #{
    id := pos_integer(),
    model := llm_rpc_model:model(),
    range := {pos_integer(), non_neg_integer()},
    slowdown => pos_integer(),
    crash_prob => float()
}.

-spec start_link(spec()) -> gen_server:start_ret().
start_link(Spec = #{id := Id}) ->
    gen_server:start_link({local, name(Id)}, ?MODULE, Spec, []).

-spec name(pos_integer()) -> atom().
name(Id) ->
    list_to_atom("llm_rpc_server_" ++ integer_to_list(Id)).

init(Spec = #{model := Model, range := {First, Last}}) ->
    counters:add(persistent_term:get({llm_rpc, starts}), 1, 1),
    State = maps:merge(#{slowdown => 1, crash_prob => 0.0}, Spec),
    %% "Load the weights": rebuild this server's layers from the model seed.
    {ok, State#{layers => llm_rpc_model:layers(Model, First, Last)}}.

handle_call({compute, X}, _From, State) ->
    maybe_crash(State),
    {reply, run(State, X), State}.

handle_cast({forward, ReplyTo, X, Route}, State) ->
    maybe_crash(State),
    Y = run(State, X),
    _ = case Route of
        [] -> ReplyTo ! {ReplyTo, Y};
        [Next | Rest] -> gen_server:cast(Next, {forward, ReplyTo, Y, Rest})
    end,
    {noreply, State}.

%% Internal

run(#{layers := Layers, slowdown := K}, X) ->
    T0 = erlang:monotonic_time(),
    Y = llm_rpc_model:apply_layers(Layers, X),
    %% A K times slower device: keep the CPU busy until K times the compute
    %% time has passed. (Repeating the work instead runs faster the second
    %% time, because the weights are then in the CPU cache.)
    case K of
        1 -> ok;
        _ -> spin_until(T0 + K * (erlang:monotonic_time() - T0))
    end,
    Y.

spin_until(Deadline) ->
    case erlang:monotonic_time() >= Deadline of
        true -> ok;
        false -> spin_until(Deadline)
    end.

maybe_crash(#{crash_prob := P}) ->
    case rand:uniform() < P of
        true -> exit(injected_fault);
        false -> ok
    end.
