%% A small synthetic network that stands in for the transformer.
%%
%% Every layer is y = x + 0.5 * tanh(W x + b), with W and b drawn from a
%% seeded random generator. Because the weights depend only on the model
%% seed and the layer index, any process (or a restarted one) can rebuild
%% exactly the same layers. All functions here are pure.
-module(llm_rpc_model).

-export([new/3, layer/2, layers/3, apply_layer/2, apply_layers/2]).
-export([input/1, rms_norm/1, generate/4, reference/3]).

-export_type([model/0, vec/0, layer/0]).

-type vec() :: [float()].
-type layer() :: {Rows :: [vec()], Bias :: vec()}.
-type model() :: #{layers := pos_integer(), dim := pos_integer(), seed := integer()}.

-spec new(pos_integer(), pos_integer(), integer()) -> model().
new(Layers, Dim, Seed) ->
    #{layers => Layers, dim => Dim, seed => Seed}.

%% Weights of layer I (1-based).
-spec layer(model(), pos_integer()) -> layer().
layer(#{dim := Dim, seed := Seed}, I) ->
    S0 = rand:seed_s(exsss, {Seed, I, 16#5eed}),
    {Rows, S1} = random_matrix(Dim, 1.0 / math:sqrt(Dim), S0),
    {Bias, _} = random_vec(Dim, 0.1, S1),
    {Rows, Bias}.

%% Layers First..Last. An empty range (First = Last + 1) gives [].
-spec layers(model(), pos_integer(), non_neg_integer()) -> [layer()].
layers(Model, First, Last) ->
    [layer(Model, I) || I <- lists:seq(First, Last)].

-spec apply_layer(layer(), vec()) -> vec().
apply_layer({Rows, Bias}, X) ->
    lists:zipwith3(
        fun(Xi, Row, B) -> Xi + 0.5 * math:tanh(dot(Row, X) + B) end,
        X, Rows, Bias).

-spec apply_layers([layer()], vec()) -> vec().
apply_layers(Layers, X) ->
    lists:foldl(fun apply_layer/2, X, Layers).

%% The first input vector of a run.
-spec input(model()) -> vec().
input(#{dim := Dim, seed := Seed}) ->
    {X, _} = random_vec(Dim, 1.0, rand:seed_s(exsss, {Seed, 0, 16#1})),
    X.

%% Scale a vector to unit root mean square, as RMSNorm does in Llama.
-spec rms_norm(vec()) -> vec().
rms_norm(X) ->
    Rms = math:sqrt(lists:sum([V * V || V <- X]) / length(X) + 1.0e-6),
    [V / Rms || V <- X].

%% Run T decoding steps. Step(X, Acc) runs all layers on X and returns
%% {Y, Acc1}; the next input is rms_norm(Y), so step t+1 needs step t,
%% as in autoregressive decoding. Returns the T outputs and the final Acc.
-spec generate(Step, vec(), non_neg_integer(), Acc) -> {[vec()], Acc} when
    Step :: fun((vec(), Acc) -> {vec(), Acc}),
    Acc :: term().
generate(Step, X0, T, Acc0) ->
    generate(Step, X0, T, Acc0, []).

generate(_Step, _X, 0, Acc, Out) ->
    {lists:reverse(Out), Acc};
generate(Step, X, T, Acc, Out) ->
    {Y, Acc1} = Step(X, Acc),
    generate(Step, rms_norm(Y), T - 1, Acc1, [Y | Out]).

%% The same run in a single process: the ground truth for every test.
-spec reference(model(), vec(), non_neg_integer()) -> [vec()].
reference(Model = #{layers := L}, X0, T) ->
    Layers = layers(Model, 1, L),
    {Out, none} = generate(fun(X, Acc) -> {apply_layers(Layers, X), Acc} end, X0, T, none),
    Out.

%% Internal

dot(As, Bs) -> dot(As, Bs, 0.0).

dot([A | As], [B | Bs], Acc) -> dot(As, Bs, Acc + A * B);
dot([], [], Acc) -> Acc.

random_matrix(Dim, Scale, S0) ->
    lists:mapfoldl(fun(_, S) -> random_vec(Dim, Scale, S) end, S0, lists:seq(1, Dim)).

random_vec(N, Scale, S0) ->
    lists:mapfoldl(
        fun(_, S) ->
            {V, S1} = rand:normal_s(S),
            {V * Scale, S1}
        end,
        S0, lists:seq(1, N)).
