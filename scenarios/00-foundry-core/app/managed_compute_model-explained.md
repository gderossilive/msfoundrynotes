# Guida a `managed_compute_model.py`

Questa guida spiega com'è composto [`managed_compute_model.py`](managed_compute_model.py)
e come si collega al profilo opzionale **Managed Compute** dello scenario 00a
(lane `00a`).

Lo script legge un ambiente `azd` già distribuito, autentica l'utente con Azure CLI,
invia un prompt sintetico al modello open-weight ospitato su GPU dedicate e stampa
risposta, latenza e consumo di token. Con `--compare` invia lo stesso prompt anche al
deployment Azure OpenAI della lane.

Non crea risorse Azure e non è un agente. Il deployment GPU è creato dal Bicep del
profilo opzionale; lo script lo usa soltanto.

## Obiettivo

Mostrare che, dopo aver scelto modello, template e GPU, **il codice applicativo non
cambia**: stesso endpoint, stessa autenticazione Entra, stesso SDK `openai`. Cambia solo
il nome del deployment passato nel campo `model`.

## Flusso generale

```text
azd env (lane 00a) --> load_managed_compute --> create_openai_client (token Entra)
                                                        |
                          complete_timed(qwen3-32b) <---+---> complete_timed(gpt-4.1-mini)  [--compare]
                                   |                                      |
                                   +---------------- report --------------+
```

## 1. Import e costanti

Lo script riusa da [`chat_completions.py`](chat_completions-explained.md) l'errore di
configurazione, i pattern di validazione, la mappa delle lane e la creazione del client.
In questo modo il comportamento di autenticazione resta identico.

`TOKEN_SCOPES` mappa due pubblici Entra: `foundry` (`https://ai.azure.com/.default`,
predefinito, quello indicato dalla documentazione corrente) e `cognitiveservices`. Il
secondo esiste perché un laboratorio Managed Compute precedente è stato verificato con quel pubblico: se il
primo fosse rifiutato, il confronto isola la causa. `THINK_BLOCK` rimuove un eventuale
blocco `<think>...</think>` prodotto da modelli con ragionamento.

## 2. `ManagedComputeDeployment` e `load_managed_compute`

La classe immutabile contiene account, nome del deployment GPU, famiglia di acceleratori,
numero di istanze e nome del deployment di confronto. La proprietà `base_url` costruisce
`https://<account>.services.ai.azure.com/openai/v1/`, la stessa rotta OpenAI-compatibile
usata dal deployment GPT.

`load_managed_compute` esegue `azd env get-values` nella cartella della lane 00a e applica
guardie esplicite:

- l'ambiente deve appartenere alla lane `00a` (`FOUNDRY_SCENARIO_LANE_ID`);
- `AZURE_MANAGED_COMPUTE_ENABLED` deve essere `true`: se il profilo non è attivo, il
  messaggio spiega come abilitarlo invece di fallire più avanti con un 404;
- account e nomi devono rispettare i pattern; l'acceleratore deve essere `A100_80GB`,
  `H100_80GB`, `H200_141GB` o `MI300_192GB`;
- le istanze devono essere un intero positivo.

Il conteggio è in **istanze del modello**, non in token al minuto né in GPU: le GPU totali
sono istanze moltiplicate per le GPU per istanza fissate dal template.

## 3. `complete_timed`

Misura con `time.perf_counter()` la durata della chiamata `chat.completions.create` con un
limite `max_tokens`. Poi:

1. rifiuta un prompt vuoto;
2. verifica che esista almeno una scelta;
3. toglie il blocco `<think>` dal testo;
4. se il testo è vuoto e `finish_reason` è `length`, segnala che il budget di output è stato
   consumato dal ragionamento e suggerisce di aumentare `--max-tokens`.

I token mancanti restano `None`, non `0`: un dato assente non è una misura. Il prompt non
viene mai incluso nel risultato.

## 4. `run`, `format_report` e `main`

`run` invia lo stesso prompt in sequenza ai deployment richiesti, usando un solo client.
`format_report` stampa una riga per chiamata (latenza, token, `finish_reason`) e il testo.
`main` traduce gli errori in codici di uscita.

## Argomenti e codici di uscita

| Argomento | Significato |
|---|---|
| `--environment` | Ambiente `azd` della lane 00a (obbligatorio) |
| `--max-tokens` | Limite di output per chiamata, 1-8192 (predefinito 1024) |
| `--compare` | Invia lo stesso prompt anche al deployment Azure OpenAI |
| `--json` | Stampa il risultato in JSON, senza il prompt |
| `--token-scope` | `foundry` (predefinito) o `cognitiveservices` |
| `prompt` | Prompt sintetico (predefinito: una frase fissa) |

| Codice | Significato |
|---|---|
| 0 | Risposta ottenuta |
| 1 | Errore di richiesta o risposta senza testo |
| 2 | Errore di configurazione |

## Come eseguirlo

Prerequisito: lane 00a distribuita con `AZURE_ENABLE_MANAGED_COMPUTE=true`, quota GPU
approvata e ruolo **Foundry User** a livello account (assegnato dal Bicep). Dalla cartella
`app`:

```bash
python managed_compute_model.py --environment <ambiente-azd>
python managed_compute_model.py --environment <ambiente-azd> --compare --json
```

## Come interpretare i risultati

La latenza di una singola chiamata include rete, coda e generazione: non è un benchmark.
Un modello più grande o con ragionamento produce più token e quindi più tempo. Per
confrontare A100 e H100 servono più richieste identiche, ripetute e con carico controllato;
questa guida non dichiara vantaggi di una famiglia sull'altra.

## Perché questa struttura è utile

I test in [`test_managed_compute_model.py`](test_managed_compute_model.py) usano mock di
`subprocess` e del client: verificano guardie di configurazione, rimozione del blocco di
ragionamento, dati d'uso mancanti, confronto sullo stesso client e assenza del prompt
nell'output JSON, senza chiamare Azure né consumare GPU.

## Stato del servizio: Microsoft Ignite 2026

Il laboratorio di questo profilo è stato eseguito il 2026-11-01, quando Managed Compute era
ancora in preview. Il 18 novembre 2026, nella sessione Ignite **BRK246** (*From open weights
to workload: Operationalizing at enterprise scale*, Manoj Bableshwar e Gulsimo Osimi, Microsoft
Foundry, con AT&T), Microsoft lo ha annunciato come generalmente disponibile
([registrazione](https://www.youtube.com/watch?v=ZIcvBT_qx2o), annuncio a
[38:11](https://youtu.be/ZIcvBT_qx2o?t=2291)), come confermano il
[post del blog Foundry](https://devblogs.microsoft.com/foundry/managed-compute-ga/) e la
[documentazione](https://learn.microsoft.com/azure/foundry/concepts/managed-compute-overview).
Dopo l'annuncio le famiglie documentate sono `A100_80GB`, `H100_80GB`, `H200_141GB` e
`MI300_192GB`, e compare l'ambito Data Zone. Il client e il Bicep di questo profilo sono stati
verificati dal vivo solo con una A100 nell'ambito globale.

## Costi, stato e pulizia

Il deployment GPU è fatturato **a ore per acceleratore** finché esiste, anche senza
richieste. Disattivare il parametro Bicep non elimina il deployment: va cancellato
esplicitamente (blocca anche l'eliminazione del resource group). Le istruzioni sono nel
[README della lane 00a](../00a-foundry-core-public/README.md#optional-managed-compute-open-weight-model-on-dedicated-gpus).

## Limiti intenzionali

- Nessuna misura di throughput, concorrenza o qualità: è una chiamata di prova.
- Nessun filtro Content Safety integrato nel percorso di inferenza.
- Il profilo usa l'ambito `GlobalManagedCompute`: nessuna garanzia di elaborazione solo
  nell'UE. L'ambito Data Zone (`DataZoneManagedCompute`, US o UE) esiste ma non è coperto.
- Adattatori LoRA e pesi propri restano in preview e non fanno parte di questo profilo.
- Il modello è open-weight: la licenza del modello va verificata separatamente.
