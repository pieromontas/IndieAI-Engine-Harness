using System;
using System.Collections.Generic;
using System.IO;
using System.Threading;
using IndieAI.Harness;
using UnityEditor;
using UnityEngine;

namespace IndieAI.Harness.Editor
{
    /// <summary>
    /// Main-thread method dispatch for bridge requests.
    /// Returning null from <see cref="Dispatch"/> means the handler will call
    /// <see cref="HarnessBridge.CompleteDeferred"/> later (used by run_scenario).
    /// </summary>
    public static class HarnessHandlers
    {
        static ScenarioRunReport _pendingReport;
        static bool _scenarioDone;
        static string _deferredResponseId;
        static Action<BridgeResponse> _deferredComplete;
        static bool _playModeHooked;
        static Scenario _scenarioToRun;
        static int _seedToRun;

        public static BridgeResponse Dispatch(BridgeRequest req, Action<BridgeResponse> completeDeferred)
        {
            switch (req.method)
            {
                case "status": return Ok(req.id, Status());
                case "console": return Ok(req.id, Console(req.paramsJson));
                case "refresh": return Ok(req.id, Refresh());
                case "capture": return Ok(req.id, Capture(req.paramsJson));
                case "scene_dump": return Ok(req.id, HarnessCapture.DumpScene());
                case "list_scenarios": return Ok(req.id, ListScenarios());
                case "run_scenario": return BeginScenario(req, completeDeferred);
                case "stop_play": return Ok(req.id, StopPlay());
                case "input": return Ok(req.id, Input(req.paramsJson));
                case "compare_baseline": return Ok(req.id, CompareBaseline(req.paramsJson));
                default:
                    return new BridgeResponse
                    {
                        id = req.id,
                        ok = false,
                        error = $"Unknown method '{req.method}'",
                        resultJson = "{}"
                    };
            }
        }

        static BridgeResponse Ok(string id, object result)
        {
            return new BridgeResponse
            {
                id = id,
                ok = true,
                error = "",
                resultJson = Serialize(result)
            };
        }

        static string Serialize(object result)
        {
            if (result == null) return "{}";
            if (result is ScenarioRunReport report)
                return ReportWriter.SerializeReport(report);
            return JsonUtility.ToJson(result);
        }

        static StatusResult Status()
        {
            var scene = UnityEngine.SceneManagement.SceneManager.GetActiveScene();
            return new StatusResult
            {
                connected = HarnessBridge.IsListening,
                unityVersion = Application.unityVersion,
                isPlaying = EditorApplication.isPlaying,
                isPaused = EditorApplication.isPaused,
                isCompiling = EditorApplication.isCompiling,
                currentScene = scene.name,
                port = HarnessBridge.Port,
                clientCount = HarnessBridge.ClientCount,
                lastRunId = HarnessBridge.LastRunId ?? ""
            };
        }

        static ConsoleResult Console(string paramsJson)
        {
            var p = ParseParams(paramsJson);
            string severity = p.Get("severity", "Warning");
            double since = 0;
            if (double.TryParse(p.Get("since", "0"), System.Globalization.NumberStyles.Float,
                    System.Globalization.CultureInfo.InvariantCulture, out var s))
                since = s;
            return new ConsoleResult { entries = ConsoleBuffer.Snapshot(severity, since) };
        }

        static RefreshResult Refresh()
        {
            var started = DateTime.UtcNow;
            AssetDatabase.Refresh();

            float timeout = 120f;
            float waited = 0f;
            while (EditorApplication.isCompiling && waited < timeout)
            {
                Thread.Sleep(50);
                waited += 0.05f;
            }

            var errors = new List<string>();
            foreach (var e in ConsoleBuffer.Snapshot("Error"))
                errors.Add(e.message);

            bool hasErrors = errors.Count > 0 || EditorUtility.scriptCompilationFailed;

            return new RefreshResult
            {
                compiled = !EditorApplication.isCompiling,
                hasErrors = hasErrors,
                errors = errors.ToArray(),
                waitSeconds = (float)(DateTime.UtcNow - started).TotalSeconds
            };
        }

        static CaptureResult Capture(string paramsJson)
        {
            var p = ParseParams(paramsJson);
            string camera = p.Get("camera", "");
            int width = 0, height = 0;
            int.TryParse(p.Get("width", "0"), out width);
            int.TryParse(p.Get("height", "0"), out height);
            string runId = p.Get("runId", "");
            if (string.IsNullOrEmpty(runId)) runId = HarnessPaths.NewRunId();

            var result = HarnessCapture.CaptureNow(runId, camera, width, height);
            ReportWriter.WriteCaptureSidecar(result);
            HarnessBridge.LastRunId = result.runId;
            return result;
        }

        static ScenarioListResult ListScenarios()
        {
            var guids = AssetDatabase.FindAssets("t:Scenario");
            var items = new List<ScenarioListItem>();
            foreach (var guid in guids)
            {
                var path = AssetDatabase.GUIDToAssetPath(guid);
                var sc = AssetDatabase.LoadAssetAtPath<Scenario>(path);
                if (sc == null) continue;
                items.Add(new ScenarioListItem
                {
                    id = sc.Id,
                    name = sc.DisplayName,
                    scene = sc.sceneName ?? "",
                    beatCount = sc.beats?.Count ?? 0,
                    assetPath = path
                });
            }
            return new ScenarioListResult { scenarios = items.ToArray() };
        }

        static BridgeResponse BeginScenario(BridgeRequest req, Action<BridgeResponse> completeDeferred)
        {
            // Recover from a client timeout that left the deferred lock set after Play already stopped.
            if (_deferredComplete != null && !EditorApplication.isPlaying && !_scenarioDone)
            {
                _deferredComplete = null;
                _scenarioToRun = null;
                _deferredResponseId = null;
            }

            // Recover when Play is up but the runner is not actually active (stale lock).
            if (_deferredComplete != null && !ScenarioRunner.IsRunning && !_scenarioDone)
            {
                _deferredComplete = null;
                _scenarioToRun = null;
                _deferredResponseId = null;
            }

            if (_deferredComplete != null)
            {
                return new BridgeResponse
                {
                    id = req.id,
                    ok = false,
                    error = "A scenario is already running.",
                    resultJson = "{}"
                };
            }

            var p = ParseParams(req.paramsJson);
            string scenarioId = p.Get("scenario", "");
            int seed = 42;
            int.TryParse(p.Get("seed", "42"), out seed);

            var scenario = FindScenario(scenarioId);
            if (scenario == null)
            {
                return new BridgeResponse
                {
                    id = req.id,
                    ok = false,
                    error = $"Scenario '{scenarioId}' not found. Create one via Assets → Create → IndieAI → Harness Scenario.",
                    resultJson = "{}"
                };
            }

            if (!p.Has("seed")) seed = scenario.defaultSeed;

            _pendingReport = null;
            _scenarioDone = false;
            _deferredResponseId = req.id;
            _deferredComplete = completeDeferred;
            _scenarioToRun = scenario;
            _seedToRun = seed;

            // Always hook play-mode exit so a stuck deferred lock can clear if Play stops early.
            EnsurePlayModeHook();
            // Paused Play mode freezes scenario Wait beats (captureDeltaTime never advances).
            if (EditorApplication.isPaused)
                EditorApplication.isPaused = false;

            if (!EditorApplication.isPlaying)
            {
                EditorApplication.isPlaying = true;
                // After play mode enters, playModeStateChanged will start the runner.
                return null; // deferred
            }

            StartRunnerNow();
            return null; // deferred
        }

        static void EnsurePlayModeHook()
        {
            if (_playModeHooked) return;
            EditorApplication.playModeStateChanged += OnPlayModeChanged;
            _playModeHooked = true;
        }

        static void OnPlayModeChanged(PlayModeStateChange state)
        {
            if (state == PlayModeStateChange.EnteredPlayMode && _deferredComplete != null && _scenarioToRun != null)
            {
                // Re-resolve scenario asset after potential domain reload
                var id = _scenarioToRun.Id;
                _scenarioToRun = FindScenario(id) ?? _scenarioToRun;
                StartRunnerNow();
            }

            if (state == PlayModeStateChange.EnteredEditMode && _deferredComplete != null && !_scenarioDone)
            {
                // Play mode exited before completion
                FinishDeferred(new BridgeResponse
                {
                    id = _deferredResponseId,
                    ok = false,
                    error = "Play mode exited before the scenario finished.",
                    resultJson = "{}"
                });
            }
        }

        static void StartRunnerNow()
        {
            if (_scenarioToRun == null || _deferredComplete == null) return;

            var runner = ScenarioRunner.Ensure();
            var scenario = _scenarioToRun;
            var seed = _seedToRun;

            runner.Begin(scenario, seed, report =>
            {
                _pendingReport = report;
                _scenarioDone = true;
                HarnessBridge.LastRunId = report.runId;
                FinishDeferred(Ok(_deferredResponseId, report));
            });
        }

        static void FinishDeferred(BridgeResponse response)
        {
            var cb = _deferredComplete;
            _deferredComplete = null;
            _scenarioToRun = null;
            _deferredResponseId = null;
            cb?.Invoke(response);
        }

        static StopPlayResult StopPlay()
        {
            bool wasPlaying = EditorApplication.isPlaying;
            bool clearedDeferred = _deferredComplete != null;
            _deferredComplete = null;
            _scenarioToRun = null;
            _deferredResponseId = null;
            _scenarioDone = false;

            if (EditorApplication.isPlaying)
                EditorApplication.isPlaying = false;

            return new StopPlayResult
            {
                wasPlaying = wasPlaying,
                isPlaying = EditorApplication.isPlaying,
                clearedDeferred = clearedDeferred
            };
        }

        static InputResult Input(string paramsJson)
        {
            var p = ParseParams(paramsJson);
            string action = p.Get("action", "");
            float duration = 0.2f;
            float.TryParse(p.Get("duration", "0.2"), System.Globalization.NumberStyles.Float,
                System.Globalization.CultureInfo.InvariantCulture, out duration);
            float value = 1f;
            float.TryParse(p.Get("value", "1"), System.Globalization.NumberStyles.Float,
                System.Globalization.CultureInfo.InvariantCulture, out value);

            if (!EditorApplication.isPlaying)
                return new InputResult { queued = false, action = action, duration = duration };

            HarnessInput.Queue(action, duration, value);
            return new InputResult { queued = true, action = action, duration = duration };
        }

        static CompareBaselineResult CompareBaseline(string paramsJson)
        {
            var p = ParseParams(paramsJson);
            string baselineName = p.Get("baseline", "default");
            string candidatePath = p.Get("candidate", "");
            bool save = p.Get("save", "false") == "true";
            float threshold = 0.95f;
            float.TryParse(p.Get("ssimThreshold", "0.95"), System.Globalization.NumberStyles.Float,
                System.Globalization.CultureInfo.InvariantCulture, out threshold);

            var baseDir = HarnessPaths.EnsureBaselinesDir();
            var baselinePath = Path.Combine(baseDir, baselineName + ".png").Replace('\\', '/');

            if (save && !string.IsNullOrEmpty(candidatePath) && File.Exists(candidatePath))
                File.Copy(candidatePath, baselinePath, true);

            return new CompareBaselineResult
            {
                baselinePath = baselinePath,
                candidatePath = candidatePath ?? "",
                ssim = -1f,
                phashDistance = -1f,
                passed = false,
                ssimThreshold = threshold,
                diffImagePath = ""
            };
        }

        static Scenario FindScenario(string idOrName)
        {
            if (string.IsNullOrEmpty(idOrName)) return null;
            var guids = AssetDatabase.FindAssets("t:Scenario");
            foreach (var guid in guids)
            {
                var path = AssetDatabase.GUIDToAssetPath(guid);
                var sc = AssetDatabase.LoadAssetAtPath<Scenario>(path);
                if (sc == null) continue;
                if (sc.Id == idOrName || sc.name == idOrName || sc.DisplayName == idOrName)
                    return sc;
            }
            return null;
        }

        struct ParamMap
        {
            public Dictionary<string, string> Map;

            public string Get(string key, string fallback)
            {
                if (Map != null && Map.TryGetValue(key, out var v)) return v;
                return fallback;
            }

            public bool Has(string key) => Map != null && Map.ContainsKey(key);
        }

        static ParamMap ParseParams(string json)
        {
            var map = new Dictionary<string, string>(StringComparer.OrdinalIgnoreCase);
            if (string.IsNullOrEmpty(json)) return new ParamMap { Map = map };

            int i = 0;
            while (i < json.Length)
            {
                int keyStart = json.IndexOf('"', i);
                if (keyStart < 0) break;
                int keyEnd = json.IndexOf('"', keyStart + 1);
                if (keyEnd < 0) break;
                string key = json.Substring(keyStart + 1, keyEnd - keyStart - 1);

                int colon = json.IndexOf(':', keyEnd + 1);
                if (colon < 0) break;

                int valueStart = colon + 1;
                while (valueStart < json.Length && char.IsWhiteSpace(json[valueStart])) valueStart++;
                if (valueStart >= json.Length) break;

                string value;
                if (json[valueStart] == '"')
                {
                    var sb = new System.Text.StringBuilder();
                    int k = valueStart + 1;
                    for (; k < json.Length; k++)
                    {
                        if (json[k] == '\\' && k + 1 < json.Length)
                        {
                            sb.Append(json[k + 1]);
                            k++;
                            continue;
                        }
                        if (json[k] == '"') break;
                        sb.Append(json[k]);
                    }
                    value = sb.ToString();
                    i = k + 1;
                }
                else
                {
                    int ve = valueStart;
                    while (ve < json.Length && json[ve] != ',' && json[ve] != '}') ve++;
                    value = json.Substring(valueStart, ve - valueStart).Trim();
                    i = ve;
                }

                if (!string.IsNullOrEmpty(key) && key != "{" && !map.ContainsKey(key))
                    map[key] = value;
            }

            return new ParamMap { Map = map };
        }
    }
}
