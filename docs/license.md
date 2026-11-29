# Licensing - read this before you deploy

There are three separate licences in play. Do not conflate them.

## 1. The model weights - GigaChat 4 37B-A4B

**Noncommercial License for Individuals 1.0**, published by Sber
(`ai-sage/GigaChat4-37B-A4B`, `ai-sage/GigaChat4-37B-A4B-GGUF`).

Practical consequences:

- Personal, non-commercial use by an individual: allowed.
- Anything business-related - internal tooling at a company, a product feature,
  a paid service, consulting delivery: **not** covered. Read the full licence
  text on the Hugging Face page; the README does not summarise it.
- Redistribution of the weights is restricted; this repository deliberately
  contains **no weights**, only a download script that pulls them from the
  upstream source under the upstream licence.

## 2. The flagship model - GigaChat 4 708B-A41B

**MIT.** Commercial use permitted. Hardware requirements (2 nodes x 8 H100 for
FP8) put it outside the scope of this project.

## 3. llama.cpp

**MIT.** Building and linking against it is unproblematic. Note that the
GigaChat4 support used here comes from an *unmerged pull request*; that code is
also MIT, but it is not a released version, so pin the commit as this project
does.

## 4. The scripts in this repository

**MIT** (see `LICENSE`). This covers only the shell scripts, the systemd unit
and the documentation written here. It grants nothing regarding the model
weights.

## Jurisdiction note

Sber is a Russian state-controlled bank subject to US and EU sanctions
restrictions. Downloading and running free software is one thing; any use that
could be construed as providing services, technology or financial benefit to a
sanctioned entity needs a compliance review. This is not legal advice - if you
are deploying in a company, ask your legal team first.

## Attribution

Model: Sber / `ai-sage` on Hugging Face, technical report at
`salute-developers/gigachat4`.
Inference engine: ggml-org/llama.cpp.
