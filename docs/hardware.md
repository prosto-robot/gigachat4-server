# Hardware fit

GigaChat 4 ships in two sizes. Only one of them is realistic on workstation
hardware.

| Model | Total / active params | Context | License | Realistic hardware |
|---|---|---|---|---|
| `GigaChat4-708B-A41B` | 708B / 41B | 1 048 576 | MIT | 2 nodes x 8 H100 80GB (FP8, TP16); Q4_K_M is 429 GB in 9 shards |
| `GigaChat4-37B-A4B` | 37B / ~4B | 1 048 576 | Noncommercial License for Individuals 1.0 | one 32 GB GPU |

The 708B is out of reach for a single workstation: even at 4-bit it is 429 GB,
which exceeds the RAM of most machines and far exceeds any consumer GPU.

Everything below is about **37B-A4B**.

## Which GGUF quant to pick

Sizes as published by `ai-sage/GigaChat4-37B-A4B-GGUF`:

| Format | Bytes | GiB | Effective bpw | Fits on |
|---|---|---|---|---|
| `Q4_K_M` | 23 253 070 016 | 21.66 | ~5.03 | 32 GB GPU (recommended) |
| `Q6_K` | 31 483 633 856 | 29.32 | ~6.81 | 48 GB GPU |
| `Q8_0` | 40 737 835 200 | 37.94 | ~8.81 | 48 GB GPU |
| `BF16` | 76 581 194 144 | 71.32 | ~16.56 | 80 GB or 2 GPUs |

## Why the context is cheap

Only **8 of the 32 layers** keep a growing KV cache. The other 24 are Gated
DeltaNet layers holding a fixed-size recurrent state, and the 8 attention
layers use multi-head latent attention, so the cache stores a compressed
latent (`kv_lora_rank` 512 + `qk_rope_head_dim` 64 = 576 values per token per
layer).

Approximate cache size, all 8 layers:

| Context | fp16 | q8_0 |
|---|---|---|
| 8K | 0.070 GiB | 0.037 GiB |
| 32K | 0.281 GiB | 0.149 GiB |
| 128K | 1.125 GiB | 0.598 GiB |
| 256K | 2.250 GiB | 1.195 GiB |
| 1M | 9.000 GiB | 4.781 GiB |

Add ~48 MiB per slot for the linear-attention state (fp32, illustrative).

**Caveat:** these are arithmetic from `config.json`, not measurements. Trust the
`KV buffer` line in the server's startup log over this table. If a build stores
expanded per-head keys instead of the compressed latent, the numbers are roughly
5x larger. Measured on an RTX 5070 Ti the table held: a 16384 context added only
a few hundred MiB on top of the weights.

## Full memory budget on a 32 GB GPU

The model card's own recipe (`-c 32768 -np 4 -ctk q8_0 -ctv q8_0 -fa on`):

| Component | GiB |
|---|---|
| Q4_K_M weights | 21.66 |
| q8_0 latent cache, 32K shared | 0.149 |
| 4 linear-attention states | ~0.19 |
| **Subtotal before compute buffers** | **~22.00** |
| Compute buffers + CUDA context | 1-3 |
| **Realistic total** | **24-26** |

So on a 32 GB card: comfortable at 32K-256K, tight at 1M.

## Sizing by GPU

| GPU | Verdict | Settings |
|---|---|---|
| 16 GB (e.g. RTX 5070 Ti) | does not fit in VRAM; experts must go to RAM | `NGL=99`, `N_CPU_MOE=16`, ctx up to ~64K; expect 50-75 tok/s |
| 24 GB (3090/4090) | fits with offload | `--n-cpu-moe 33`, short context |
| **32 GB (5090)** | **the sweet spot** | `-ngl 99`, `N_CPU_MOE=0`, 128K-256K context |
| 48 GB (RTX A6000 / 6000 Ada) | room for Q6_K or Q8_0 | `-ngl 99`, 256K+ |
| 80 GB (H100/A100) | Q8_0 + full context | use vLLM/SGLang instead for throughput |

### Measured 16 GB boundary

This page previously said only "does not fit". Measured on RTX 5070 Ti
(16303 MiB, driver 615.71.09), Q4_K_M, `-ngl 99 -fa on -ctk q8_0 -ctv q8_0`:

| N_CPU_MOE | CTX | VRAM used | decode |
|---|---|---|---|
| 24 | 16384 | 8595 MiB | 53 tok/s |
| 20 | 16384 | 11117 MiB | 53 tok/s |
| **16** | **16384** | **13639 MiB** | **70-74 tok/s** |
| 12 | 16384 | CUDA OOM | - |
| 8 | 16384 | CUDA OOM | - |
| 16 | 32768 | 13819 MiB | 64 tok/s |
| 16 | 65536 | 14179 MiB | 73 tok/s |

Reproduce with `scripts/sweep-vram.sh`. Full offload on this card fails with
`allocating 21993.85 MiB on device 0: cudaMalloc failed: out of memory`.

## CPU-only

Works, and the MoE design makes it tolerable: only ~2.5 GB of weights are read
per token at Q4_K_M. The model card measures **16.8 tok/s** on 2x EPYC 9474F
(25.0 with MTP-3). A desktop CPU with two memory channels will be slower -
use the bandwidth ceiling below.

## Bandwidth ceiling

```
tok/s ~= (memory bandwidth GB/s) * (efficiency ~0.3-0.5) / (active bytes per token)
active bytes ~= active_params * bits_per_weight / 8   # 4e9 * 5.03 / 8 ~= 2.5 GB for Q4_K_M
```

| Memory | Bandwidth | Rough ceiling |
|---|---|---|
| dual-channel DDR5-6400 | ~100 GB/s | ~15-20 tok/s |
| 8-channel DDR4-2666 | ~170 GB/s | ~25-35 tok/s |
| RTX 5090 GDDR7 | 1792 GB/s | ~200-350 tok/s |
| H100 HBM3 | 3350 GB/s | ~400+ tok/s |

Treat these as upper bounds. Measure with `make bench` or
`scripts/test-container.sh`.

## Disk

The weights are 23.3 GB and the llama.cpp CUDA build tree is another ~3-5 GB.
Plan for **30 GB free**, plus room for the Hugging Face cache if you do not use
`--local-dir` cleanup. On a small NVMe, point `MODEL_DIR` at the biggest
filesystem before running `03-download-model.sh`.

In the container path the runtime image is small (2.48 GB for the verified
CUDA 13.1.0 build), but the build cache keeps the devel image and object layers
around until `podman system prune`.
