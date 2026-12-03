%% Split L layers across servers in proportion to weights, like the
%% --tensor-split option of llama.cpp (by default llama.cpp uses each
%% device's free memory as its weight).
-module(llm_rpc_split).

-export([ranges/2]).

%% One {First, Last} range per weight, contiguous and covering 1..L.
%% A server whose share rounds to zero gets an empty range {K + 1, K}.
-spec ranges(pos_integer(), [number()]) -> [{pos_integer(), non_neg_integer()}].
ranges(L, Weights = [_ | _]) ->
    Cumulative = cumulative(Weights),
    Total = lists:last(Cumulative),
    true = Total > 0,
    Bounds = [0 | [round(L * C / Total) || C <- Cumulative]],
    pairs(Bounds).

cumulative(Weights) ->
    {Cum, _} = lists:mapfoldl(fun(W, Sum) -> {W + Sum, W + Sum} end, 0, Weights),
    Cum.

pairs([A, B | Rest]) -> [{A + 1, B} | pairs([B | Rest])];
pairs([_]) -> [].
