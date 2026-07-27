using System;
using System.Collections;
using System.Collections.Generic;
using UnityEngine;
using UnityEngine.SceneManagement;

namespace IndieAI.Harness
{
    /// <summary>
    /// Runs a Scenario deterministically inside Play mode.
    /// Editor code starts Play mode then invokes <see cref="Begin"/>.
    /// </summary>
    public class ScenarioRunner : MonoBehaviour
    {
        public static ScenarioRunner Instance { get; private set; }
        public static bool IsRunning { get; private set; }
        public static ScenarioRunReport LastReport { get; private set; }

        Scenario _scenario;
        int _seed;
        Action<ScenarioRunReport> _onComplete;
        float _prevCaptureDelta;
        bool _ownedCaptureDelta;

        public static ScenarioRunner Ensure()
        {
            if (Instance != null) return Instance;
            var go = new GameObject("[AIHarness.ScenarioRunner]");
            DontDestroyOnLoad(go);
            Instance = go.AddComponent<ScenarioRunner>();
            return Instance;
        }

        void OnDestroy()
        {
            if (Instance == this) Instance = null;
            // Domain reload disabled: clear sticky static if Play stops mid-run.
            IsRunning = false;
        }

        public void Begin(Scenario scenario, int seed, Action<ScenarioRunReport> onComplete)
        {
            if (IsRunning)
            {
                onComplete?.Invoke(new ScenarioRunReport
                {
                    runId = HarnessPaths.NewRunId(),
                    ok = false,
                    error = "A scenario is already running.",
                    beats = Array.Empty<BeatReport>(),
                    violations = Array.Empty<HeuristicViolation>(),
                    imagePaths = Array.Empty<string>(),
                    implicatedAssets = Array.Empty<string>(),
                    console = Array.Empty<ConsoleEntry>()
                });
                return;
            }

            _scenario = scenario;
            _seed = seed;
            _onComplete = onComplete;
            StartCoroutine(RunCoroutine());
        }

        IEnumerator RunCoroutine()
        {
            IsRunning = true;
            ConsoleBuffer.EnsureSubscribed();
            ConsoleBuffer.Clear();
            HarnessInput.Clear();
            Heuristics.EnsureRecorders();

            var runId = HarnessPaths.NewRunId();
            var started = DateTime.UtcNow;
            var beatReports = new List<BeatReport>();
            var allImages = new List<string>();
            var allViolations = new List<HeuristicViolation>();
            CaptureMetrics finalMetrics = null;
            string error = null;
            bool ok = true;

            // Determinism
            UnityEngine.Random.InitState(_seed);
            _prevCaptureDelta = Time.captureDeltaTime;
            Time.captureDeltaTime = _scenario.captureDeltaTime > 0 ? _scenario.captureDeltaTime : (1f / 60f);
            _ownedCaptureDelta = true;

            // NOTE: cannot yield inside try/catch — keep yields outside catch blocks.
            if (!string.IsNullOrEmpty(_scenario.sceneName))
            {
                var op = SceneManager.LoadSceneAsync(_scenario.sceneName, LoadSceneMode.Single);
                if (op == null)
                {
                    error = $"Failed to load scene '{_scenario.sceneName}'. Is it in Build Settings?";
                    ok = false;
                }
                else
                {
                    while (!op.isDone) yield return null;
                }
            }

            if (ok)
            {
                float elapsed = 0f;
                var beats = _scenario.beats ?? new List<ScenarioBeat>();
                for (int i = 0; i < beats.Count; i++)
                {
                    var beat = beats[i];
                    var br = new BeatReport
                    {
                        index = i,
                        type = beat.type.ToString(),
                        detail = beat.label ?? beat.action ?? "",
                        elapsedSeconds = elapsed,
                        imagePath = "",
                        violations = Array.Empty<HeuristicViolation>()
                    };

                    switch (beat.type)
                    {
                        case ScenarioBeatType.Wait:
                        {
                            float t = 0f;
                            float dur = Mathf.Max(0f, beat.duration);
                            while (t < dur)
                            {
                                float dt = Time.captureDeltaTime > 0 ? Time.captureDeltaTime : Time.deltaTime;
                                HarnessInput.Tick(dt);
                                t += dt;
                                elapsed += dt;
                                yield return null;
                            }
                            break;
                        }
                        case ScenarioBeatType.WaitFrames:
                        {
                            int n = Mathf.Max(1, beat.frames);
                            for (int f = 0; f < n; f++)
                            {
                                float dt = Time.captureDeltaTime > 0 ? Time.captureDeltaTime : Time.deltaTime;
                                HarnessInput.Tick(dt);
                                elapsed += dt;
                                yield return null;
                            }
                            break;
                        }
                        case ScenarioBeatType.Input:
                        {
                            HarnessInput.Queue(beat.action, beat.duration);
                            float t = 0f;
                            float dur = Mathf.Max(0.016f, beat.duration);
                            while (t < dur)
                            {
                                float dt = Time.captureDeltaTime > 0 ? Time.captureDeltaTime : Time.deltaTime;
                                HarnessInput.Tick(dt);
                                t += dt;
                                elapsed += dt;
                                yield return null;
                            }
                            br.detail = $"input:{beat.action} x{beat.duration:F2}s";
                            break;
                        }
                        case ScenarioBeatType.Capture:
                        {
                            yield return null;
                            CaptureResult capture;
                            try
                            {
                                capture = HarnessCapture.CaptureNow(runId + "_b" + i, null, 0, 0);
                            }
                            catch (Exception ex)
                            {
                                ok = false;
                                error = ex.Message;
                                Debug.LogException(ex);
                                br.detail = "capture failed: " + ex.Message;
                                beatReports.Add(br);
                                goto Finish;
                            }

                            string destDir = HarnessPaths.EnsureRunDir(runId);
                            string dest = System.IO.Path.Combine(destDir, $"beat_{i:D2}.png");
                            if (!string.IsNullOrEmpty(capture.imagePath) && System.IO.File.Exists(capture.imagePath))
                            {
                                try
                                {
                                    if (System.IO.File.Exists(dest)) System.IO.File.Delete(dest);
                                    System.IO.File.Move(capture.imagePath, dest);
                                    capture.imagePath = dest.Replace('\\', '/');
                                }
                                catch
                                {
                                    // keep original path
                                }
                            }

                            br.imagePath = capture.imagePath;
                            br.violations = capture.violations ?? Array.Empty<HeuristicViolation>();
                            allImages.Add(capture.imagePath);
                            if (capture.violations != null)
                                allViolations.AddRange(capture.violations);
                            finalMetrics = capture.metrics;
                            ReportWriter.WriteCaptureSidecar(capture);
                            break;
                        }
                    }

                    br.elapsedSeconds = elapsed;
                    beatReports.Add(br);
                }
            }

        Finish:
            if (_ownedCaptureDelta)
            {
                Time.captureDeltaTime = _prevCaptureDelta;
                _ownedCaptureDelta = false;
            }
            HarnessInput.Clear();

            var finished = DateTime.UtcNow;
            var report = new ScenarioRunReport
            {
                runId = runId,
                scenarioId = _scenario.Id,
                scenarioName = _scenario.DisplayName,
                seed = _seed,
                ok = ok && allViolations.Find(v => v.severity == "error") == null,
                error = error,
                startedAt = started.ToString("o"),
                finishedAt = finished.ToString("o"),
                durationSeconds = (float)(finished - started).TotalSeconds,
                beats = beatReports.ToArray(),
                finalMetrics = finalMetrics,
                violations = allViolations.ToArray(),
                imagePaths = allImages.ToArray(),
                implicatedAssets = ReportWriter.CollectImplicated(allViolations),
                console = ConsoleBuffer.Snapshot("Warning")
            };

            if (ok && report.violations != null)
            {
                foreach (var v in report.violations)
                {
                    if (v != null && v.severity == "error")
                    {
                        report.ok = false;
                        break;
                    }
                }
            }

            ReportWriter.WriteReport(report);
            LastReport = report;
            IsRunning = false;

            var cb = _onComplete;
            _onComplete = null;
            cb?.Invoke(report);
        }
    }
}
