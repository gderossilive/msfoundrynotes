# Lane 01c-basic-setup tests

Esegue i controlli comuni e verifica la rete privata Foundry:

```bash
./test/test-scenario.sh
TEST_AZD_ENV=dev-8bf796ce ./test/test-scenario.sh --live
TEST_AZD_ENV=dev-8bf796ce TEST_TUNNEL_PORT=50026 ./test/test-scenario.sh --e2e
```

La modalità e2e usa la jumpbox e Azure Bastion dello specifico ambiente azd.
