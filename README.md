# erlang-llm-rpc

llama.cpp's RPC backend splits a model's layers across `ggml-rpc-server` hosts. Every intermediate result goes back through the main host, and if one server crashes, the whole run aborts. This project rebuilds that design in Erlang/OTP. Each server is a supervised process: when it crashes, its supervisor restarts it, the host sends the request again, and the output stays bit-identical to a single-process run.

![Results overview](results/overview.png)

Measured on one machine (AMD Ryzen 7 8845H, 16 logical cores, Docker Desktop on Windows, OTP 29). Each number is the median of 9 rounds, and every configuration runs once per round, so that slow spells of the machine hit all of them alike. Differences below about 10% are within run-to-run noise.

| Experiment | Result |
| --- | --- |
| One request, 1 to 8 servers, each server on its own Erlang node | Relay drops from 355 to 166 steps/s (−53%), direct from 355 to 196 (−45%). With all servers in one VM: 421 to 508 steps/s at any server count. |
| 1 to 16 concurrent requests on 4 servers (relay) | 503 to 1,759 steps/s (3.5×) |
| Server 4 twice as slow, 8 concurrent requests: equal split (7+7+7+7) vs. split by speed (8+8+8+4) | 906 to 1,442 steps/s (1.59×; the slowest stage predicts 1.75×) |
| Each request crashes its server with probability 10%, 1,000 steps, 5 runs | 447 server restarts per run (relay); output bit-identical in every run. Relay slows from 424 to 257 steps/s (−39%); direct, which reruns whole steps, from 379 to 194 (−49%). |

One request gains nothing from more servers, because only one server works at a time, and over TCP every extra server adds hops. Splitting the layers pays off when several requests are in flight, as the servers then work like pipeline stages. Every run in every experiment is checked against the single-process output.

```sh
docker run --rm -v "$PWD":/work -w /work erlang:29.1.3 \
  sh -c "rebar3 do xref, dialyzer, eunit, proper, ct && sh scripts/bench.sh full"
python scripts/plot.py   # redraws results/overview.png from the CSV files
```

## How it maps to llama.cpp

Read from llama.cpp master at commit `f727eab` (December 2026).

| llama.cpp | Here |
| --- | --- |
| `llama-cli --rpc host1,host2,...` drives the run | `llm_rpc` (the host) |
| Each `ggml-rpc-server` holds a contiguous range of layers | `llm_rpc_server`, a `gen_server` |
| Layers split in proportion to free memory, or to `--tensor-split` | `llm_rpc_split:ranges/2`, split by weights |
| Tensors between two servers go through the host: `src and dst are on different servers, falling back to a host copy` (`ggml-rpc.cpp`) | `relay` mode (default) |
| No server-to-server path | `direct` mode: each server sends its result to the next one |
| A crashed server ends the run: `GGML_ABORT("Remote RPC server crashed or returned malformed response")` | The supervisor restarts the server and the host retries |

The model is a stand-in, not a transformer: 28 layers (as many as Llama-3.2-3B), each `y = x + 0.5·tanh(Wx + b)` with dimension 64, and the next step's input is the RMS-normalised output of the previous one. The weights come from a seed, so a restarted server rebuilds exactly the same layers. Floats are sent between processes and nodes without loss, so every test compares outputs with exact equality.

## Design

```
llm_rpc_sup (one_for_one)
└── llm_rpc_server_sup (one_for_one)
    ├── llm_rpc_server_1   layers 1..7
    ├── llm_rpc_server_2   layers 8..14
    └── ...
```

- `llm_rpc_model` and `llm_rpc_split` are pure functions: the layers, one decoding loop (`generate/4`, shared by the single-process reference and the cluster), and the layer split.
- `llm_rpc_server` has no error handling of its own. For experiments it can crash on a request with a given probability, or run K times slower (it keeps the CPU busy for K times its compute time).
- `llm_rpc` is the host. In `relay` mode it calls each server in turn with `gen_server:call`; after a crash only that server's part of the step runs again, because the host still holds its input. In `direct` mode the servers pass the activation along with `gen_server:cast` and the last one replies; the host monitors every server on the route, and after a crash the whole step runs again. Retries back off from 1 to 50 ms while the supervisor restarts the server.
- Servers are addressed as `{Name, Node}`, so the same host code drives servers in its own VM or on other Erlang nodes.
- The server supervisor allows 1,000 restarts per second instead of the OTP default of one per five seconds, because the experiments crash servers on purpose.

## Tests

| Suite | What it checks |
| --- | --- |
| EUnit (`test/llm_rpc_tests.erl`) | The split, reproducible weights, RMS normalisation; relay and direct output equal to the reference; a server killed every 5 ms during 3,000 steps |
| PropEr (`test/prop_llm_rpc.erl`) | 100 random cases each: the split covers every layer once and each share is within one layer of its exact proportion; any model, split and mode gives the reference output; the same with a 20% crash chance on every request |
| Common Test (`test/llm_rpc_dist_SUITE.erl`) | Servers on three peer nodes, so activations travel over TCP; a remote server killed every 10 ms during 1,000 steps |
| xref, Dialyzer | Undefined or unused functions; type errors against the `-spec`s |

GitHub Actions (`.github/workflows/ci.yml`) and the `Jenkinsfile` run the same steps in the same `erlang:29.1.3` image, plus a short benchmark run. `jenkins/` holds a local Jenkins (configuration as code) that runs the pipeline: `jenkins/run.sh <git URL>`.

## Limitations

- The model is synthetic, and none of llama.cpp's code is used; the project reproduces the distribution design, not the inference engine.
- Everything runs on one machine. "Nodes" are separate Erlang VMs talking over loopback TCP, not a real network, so the communication cost is far below that of an Ethernet cluster.
- Fault injection crashes server processes. A node or machine failure, or a network split, is not handled: the host retries 40 times with back-off and then gives up.
- A slow server is simulated by busy-waiting, not by slower hardware.
- Throughput is measured on a laptop through Docker Desktop, where repeated measurements of the same configuration vary by about 10%.
