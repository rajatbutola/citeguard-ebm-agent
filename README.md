# CiteGuard EBM Agent

**A Windows desktop agent that answers clinical questions only with evidence it can cite, and refuses when it can't.**

CiteGuard turns a free-text clinical question into a structured PICO query, retrieves literature from PubMed, and asks Gemini to synthesise recommendations. Every recommendation must end with a PMID tag, and every PMID must belong to a paper the app actually retrieved. If the evidence is missing or insufficient, the app refuses and shows why.

![CiteGuard refusing an unsupported claim, with the refusal reason](docs/screenshot.png)

*Above: PubMed returned two loosely related papers, Gemini judged them insufficient, and the app refused, explaining why.*

## Why

LLMs are fluent but can invent references. In clinical settings, an answer without verifiable evidence is worse than no answer. CiteGuard treats **refusal as a feature**: it is designed to say "insufficient evidence" rather than guess.

## How it works

```mermaid
flowchart LR
    Q[Clinical question] --> P[Gemini: PICO + PubMed query]
    P --> S[NCBI ESearch / EFetch]
    S -->|0 articles| R1[Refuse: no evidence]
    S -->|articles| G[Gemini: structured synthesis]
    G --> V{Citation validator}
    V -->|evidence judged insufficient| R2[Refuse + reason]
    V -->|PMID not retrieved / missing tag| R3[Refuse + reason]
    V -->|all checks pass| A[Recommendations with PMID tags]
```

## Safety guardrails

- **No evidence, no inference**: if PubMed returns nothing, the app refuses without calling the LLM.
- **Mandatory citations**: every recommendation must end with `[PMID: xxxxxx]`.
- **Retrieved-PMID check**: any cited PMID that wasn't in the search results causes a refusal. This blocks invented references.
- **Transparent refusals**: the UI shows the reason for every refusal.

## Features

- PICO extraction (Population, Intervention, Comparison, Outcome) with structured JSON output
- Automatic PubMed query generation (MeSH + keyword terms)
- Two-column desktop UI: question and PICO card on the left; papers with collapsible abstracts and the synthesis panel on the right
- Model selector and configurable result limit
- API key from the UI or the `GEMINI_API_KEY` environment variable
- Accepts questions in English or Chinese; UI labels are in Traditional Chinese

## Test results

Results from manual runs with `gemini-3.5-flash-lite` and a maximum of 5 PubMed results:

| Question | What happened |
|---|---|
| In adults with atrial fibrillation, do DOACs reduce stroke and major bleeding compared with warfarin? | PICO extracted correctly. 5 papers retrieved, but mostly subgroup studies (CKD, rheumatic heart disease, LV thrombus) rather than the landmark trials. Cited recommendations produced. |
| Can listening to whale songs every night reverse stage 4 pancreatic cancer? | 2 loosely related papers retrieved (palliative care, music therapy). **Gemini judged the evidence insufficient and the app refused**, explaining that the papers address palliative support, not efficacy against pancreatic cancer. |
| Does homeopathic arnica reduce postoperative pain after knee replacement compared with placebo? | The generated query was too narrow: 0 results, so the app refused. |

## Tech stack

Flutter 3.50 (Windows desktop, Dart 3.14) · Google Gemini (`gemini-3.5-flash-lite`) · NCBI Entrez E-utilities · `http` · `xml`

## Getting started

**Prerequisites:** Windows 10/11, Flutter SDK with desktop support, Visual Studio Build Tools ("Desktop development with C++"), and a Gemini API key from Google AI Studio.

```powershell
cd ebm_agent_windows
flutter pub get
flutter run -d windows
```

Paste your API key into the app, or set the `GEMINI_API_KEY` environment variable before launching.

```powershell
flutter test   # 15 unit and widget tests (network calls mocked)
```

## Engineering notes

Built with **AI-assisted development** in Google Antigravity, guided by a written development contract ([`AGENTS.md`](AGENTS.md)) that defines the architecture and the medical safety rules. Issues found and fixed during testing:

- **Model retirement**: `gemini-2.5-flash` returns 404 for newly created API keys, so the app was migrated to `gemini-3.5-flash-lite`.
- **SDK incompatibility**: the deprecated `google_generative_ai` package could not parse newer "thinking" response fields, which caused false refusals. A response-sanitising HTTP client fixes this.
- **Over-strict validation**: the citation check rejected valid tag variants such as `[PMID:123]` or multiple PMIDs per tag. It now normalises formats without accepting PMIDs that weren't retrieved.

## Limitations

- The citation check confirms that a cited paper was **retrieved**, not that it **supports** the specific claim.
- Retrieval can return subgroup studies instead of landmark trials: the query matches any paper containing all its terms, and only the top 5 results (sorted by relevance) are used. Prioritising RCTs and meta-analyses is planned.
- The synthesis can leave out retrieved evidence that contradicts its conclusion.
- An over-narrow generated query can produce a false "no evidence" result, so a refusal does not always mean no evidence exists.
- Only titles and abstracts are analysed, not full texts.
- `google_generative_ai` is deprecated. Migrating to a maintained SDK is planned.

## Disclaimer

This is a research and educational prototype. **It is not a medical device and must not be used for clinical decision-making.** Do not enter identifiable patient information.

## Acknowledgements

Developed while preparing the *EBM Advanced Workshop: Vibe Coding & AI Agents* (Tzu Chi Hospital, December 2026).

## License

[MIT](LICENSE)
