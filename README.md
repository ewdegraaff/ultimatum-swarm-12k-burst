# Ultimatum swarm 12k burst

![The visual: 37,044 capsules launched across three waves, with the reject rate per offer for each wave against the real people](docs/screenshot.png)

**Built with [Murmur](https://github.com/murmur-nexus/murmur).**

**12,348 sealed capsules per wave.** Each capsule is one
`mur run` that plays one real person facing one offer in the ultimatum game, asks a language model for that person's answer, and
exits. Three waves (2,058 people × 6 offers each), one capsule, a different configuration per wave:

| Wave | Model | Persona |
|---|---|---|
| A | Llama 3.1 8B Instruct | none |
| B | Llama 3.1 8B Instruct | the person's own written self-description and Big Five scores |
| C | Minitaur 8B (Llama 3.1 8B fine-tuned on human choices), prompted in its transcript style | none |

The people are the 2,058 participants of [Twin-2K-500](https://huggingface.co/datasets/LLM-Digital-Twin/Twin-2K-500). Every
capsule is scored against the answer of the person it stands in for. Open `visual/index.html` to see a recorded run replayed.

Wave B's profile leaves out anything from the ultimatum game and the related money games. The results of the recorded run
are in [docs/RESULTS.md](docs/RESULTS.md).

## Run it yourself

Point your coding agent at [`START_HERE.md`](START_HERE.md). In that session the agent:

- checks what you already have and tells you what is missing;
- asks you for the few things only you can do: log in to your cloud account, accept the Llama licence on Hugging Face,
  create a token;
- shows you the cheapest and the fastest machine available to you, with today's prices, and waits for your yes;
- runs the experiment, reports its progress and cleans up at the end (on AWS it removes the machine);
- adds your run to the visual, next to the recorded ones ("Single-host proof run" and "Multi-host proof run" in its run picker).

## What it takes

A run costs a couple of dollars and takes between about 30 minutes and a few days, depending on the infrastructure you
use: a cloud account that already has GPU quota is quick, a new one can wait days for it. It needs a Linux machine with an
NVIDIA GPU of about 45 GB, at AWS, another cloud or your own.

The recorded run used an AWS `g6e.16xlarge` (1× L40S GPU, 64 vCPU). It took about 25 minutes (starting the machine,
installing the model server, downloading the models and the dataset, then the three waves) and cost about $4 on demand
(about $2 on spot).

## Data, models and licence

- **Twin-2K-500**: CC BY 4.0, see the dataset card ([arXiv 2505.17479](https://arxiv.org/abs/2505.17479)). Downloaded, not redistributed here.
- **Llama 3.1** is under the Llama 3.1 Community License; **Minitaur** ([marcelbinz/Llama-3.1-Minitaur-8B](https://huggingface.co/marcelbinz/Llama-3.1-Minitaur-8B))
  is a fine-tune of it on Psych-101. You need your own access to the weights.
- This repository: Apache-2.0, see `LICENSE`.

The numbers describe one recorded run with these prompts on one machine type.
