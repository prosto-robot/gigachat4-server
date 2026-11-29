# Benchmarks and quality

All figures below are **the publisher's own measurements** from the model card
(`ai-sage/GigaChat4-37B-A4B-GGUF`, GGUF release of 2026-11-20, llama.cpp commit
`0541e50e2f`). No independent reproduction existed at the time of writing.

## Decode speed, Q4_K_M, single stream

| Hardware | MTP off | MTP-3 | Speedup | Draft acceptance |
|---|---|---|---|---|
| 8x H100 80 GB | 150.4 tok/s | 213.3 tok/s | 1.42x | 0.612 |
| 2x EPYC 9474F (CPU only) | 16.8 tok/s | 25.0 tok/s | 1.49x | 0.596 |

Same table across formats on 8x H100:

| Format | MTP off | MTP-3 |
|---|---|---|
| Q4_K_M | 150.4 | 213.3 |
| Q6_K | 144.3 | 177.1 |
| Q8_0 | 139.8 | 188.9 |
| BF16 | 114.4 | 159.2 |

Note the inversion: the *smaller* quant decodes *faster*, which is what you
expect from a bandwidth-bound MoE.

## Batch scaling (8x H100, Q4_K_M)

| Batch | MTP off | MTP-3 | Speedup |
|---|---|---|---|
| 1 | 149.3 | 217.5 | 1.46x |
| 16 | 676.6 | 635.2 | **0.94x** |

Practical rule: **MTP on for one interactive user, MTP off for a busy shared
server.**

## Quality, 37B vs the usual comparison point

Sber compares the 37B against Qwen3.6-35B-A3B. Self-reported:

| Benchmark | GigaChat 4 37B | Qwen3.6-35B-A3B |
|---|---|---|
| SWE-bench Verified | **70.80** | 63.40 |
| SWE-bench Multilingual | **61.67** | 59.70 |
| LiveCodeBench v6 | **52.00** | 46.45 |
| Terminal-Bench 2.0 | 38.20 | 44.90 |
| Terminal-Bench 2.1 | 39.33 | **46.10** |

Reading: stronger on repository-level bug fixing and on multilingual code,
weaker on agentic terminal work. If your workload is "agent drives a shell",
the Qwen-class model is still the better default; if it is "fix this code" or
"read this long Russian document", GigaChat is competitive or ahead.

Other self-reported numbers for the 37B: AIME 2026 mean@8 = 92 (reasoning),
JSONSchemaBench = 96 (reasoning), SWE-bench Verified = 70.80 (instant).

## Does MTP hurt quality?

The card's own 200-example check, Q4_K_M, temperature 1.0:

| Task | Mode | MTP off | MTP-3 |
|---|---|---|---|
| GSM8K | reasoning | 0.950 | 0.940 |
| GSM8K | instant | 0.920 | 0.920 |
| MMLU | reasoning | 0.890 | 0.895 |
| MMLU | instant | 0.845 | 0.835 |

Differences of one point on 200 examples are sampling noise. MTP is a speed
knob, not a quality knob.

## Quantisation quality

Third-party GGUF builds report WikiText-2 KL divergence of 0.0109 and 96.1%
top-1 agreement with BF16 for Q4_K_M, which is a good result for a 4-bit MoE.
If you need to decide between Q4_K_M and Q6_K, run 100 of your own prompts
through both - that beats any published number.

## What is not published

- No independent long-context test of the 1M window.
- No single-consumer-GPU throughput table. The numbers in `docs/hardware.md`
  are bandwidth arithmetic, not measurements. Run `make bench` on your box and
  compare.
