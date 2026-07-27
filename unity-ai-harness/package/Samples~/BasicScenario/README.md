# Basic scenario sample

1. Create a Scene with a Camera and a capsule tagged with **Harness Probe**.
2. Create **Assets → Create → IndieAI → Harness Scenario**.
3. Set `scenarioId` to `smoke`.
4. Add beats: Wait 0.25s → Capture.
5. From MCP: `unity_run_scenario` with `scenario: "smoke"`.
