# Phase 16: Local Ollama Model Selection & CPU Benchmark

Measured locally on CPU via [benchmark_ollama.py](file:///d:/Projects/gst-compliance/services/ai-service/benchmark_ollama.py) (raw output in [ollama_benchmark.json](file:///d:/Projects/gst-compliance/services/ai-service/ollama_benchmark.json)).

## 1. Embedding Model
| Model | Dimensions | Cold Load + Embed Latency (ms) | Selected |
| :--- | :---: | :---: | :---: |
| `nomic-embed-text` | 768 | `1992.69` | **Yes** (matches `ai_chunks.embedding vector(768)`) |

## 2. Candidate Chat Models (CPU)
| Model | Size | Wall Time incl. Load (ms) | Tokens Generated | Generation Speed (tok/s) | Role |
| :--- | :---: | :---: | :---: | :---: | :--- |
| `qwen3:4b-instruct` | 2.5 GB | `30419.53` | 24 | `9.32` | **Default** (best instruction adherence vs speed) |
| `qwen2.5:3b` | 1.9 GB | `21897.07` | 20 | `13.29` | **Fallback** (fastest CPU response) |
| `qwen2.5:7b` | 4.7 GB | `47892.52` | 22 | `6.46` | Not selected (too slow on CPU) |

## 3. Selection Summary
- **Default chat model**: `qwen3:4b-instruct`
- **Fallback chat model**: `qwen2.5:3b`
- **Embedding model**: `nomic-embed-text` (`768` dimensions)

