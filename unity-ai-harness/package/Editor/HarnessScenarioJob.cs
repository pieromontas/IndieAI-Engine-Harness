using System;
using IndieAI.Harness;
using UnityEditor;
using UnityEngine;

namespace IndieAI.Harness.Editor
{
    /// <summary>
    /// Takes a run_scenario request from "waiting for the editor" through Play mode to the
    /// report. The job is saved, so it carries on after the domain reload that entering
    /// Play mode causes by default.
    /// </summary>
    public static class HarnessScenarioJob
    {
        const string JobKey = "IndieAI.Harness.ScenarioJob";
        const string BackgroundKey = "IndieAI.Harness.RestoreRunInBackground";
        const double StallSeconds = 30;
        const double EnterSeconds = 120;

        const string Queued = "queued";     // waiting for compilation or a Play mode change to settle
        const string Entering = "entering"; // isPlaying was set, waiting for EnteredPlayMode
        const string Running = "running";

        [Serializable]
        class Job
        {
            public string id;
            public string assetPath;
            public int seed;
            public string phase;
        }

        static Job _job;
        static double _lastTick;
        static double _waited;
        static int _lastFrame;

        public static bool IsActive => _job != null;

        /// <summary>Called once per domain load.</summary>
        public static void Initialize()
        {
            EditorApplication.playModeStateChanged -= OnPlayModeChanged;
            EditorApplication.playModeStateChanged += OnPlayModeChanged;

            var json = SessionState.GetString(JobKey, "");
            if (string.IsNullOrEmpty(json)) return;
            _job = JsonUtility.FromJson<Job>(json);
            ResetWait();
            if (_job.phase != Running) return;
            Time.captureDeltaTime = 0; // set by the runner, whose saved value the reload discarded
            Fail("Scripts were recompiled while the scenario was running. Run it again.");
        }

        public static void Begin(string id, string assetPath, int seed, Action<BridgeResponse> reply)
        {
            HarnessJobs.Begin(id, reply);
            _job = new Job { id = id, assetPath = assetPath, seed = seed };
            SetPhase(Queued);
            Tick();
        }

        /// <summary>Ends the active job with an error. Returns false when there was none.</summary>
        public static bool Cancel(string error)
        {
            if (_job == null) return false;
            Fail(error);
            return true;
        }

        public static void Tick()
        {
            if (_job == null) return;

            // Cap each step so one long hitch (scene load, shader compile) is not read as a stall.
            double now = EditorApplication.timeSinceStartup;
            _waited += Math.Min(now - _lastTick, 1.0);
            _lastTick = now;

            switch (_job.phase)
            {
                case Queued:
                    TickQueued();
                    break;
                case Entering:
                    if (EditorApplication.isPlayingOrWillChangePlaymode)
                    {
                        if (_waited > EnterSeconds) Fail("Unity did not finish entering Play mode.");
                    }
                    else if (_waited > 5)
                    {
                        Fail(PlayBlockedReason());
                    }
                    break;
                case Running:
                    TickRunning();
                    break;
            }
        }

        static void TickQueued()
        {
            bool playing = EditorApplication.isPlaying;
            bool changing = playing != EditorApplication.isPlayingOrWillChangePlaymode;
            if (EditorApplication.isCompiling || EditorApplication.isUpdating || changing)
            {
                if (_waited > EnterSeconds) Fail("Unity stayed busy compiling or importing.");
                return;
            }

            if (playing)
            {
                StartRunner();
                return;
            }

            if (EditorUtility.scriptCompilationFailed)
            {
                Fail(PlayBlockedReason());
                return;
            }

            SetPhase(Entering);
            KeepRunningInBackground();
            EditorApplication.isPlaying = true;
        }

        static void TickRunning()
        {
            if (!ScenarioRunner.IsRunning)
            {
                Fail("The scenario runner was destroyed before the scenario finished. Does the game delete DontDestroyOnLoad objects?");
                return;
            }

            if (Time.frameCount != _lastFrame)
            {
                _lastFrame = Time.frameCount;
                _waited = 0;
                return;
            }

            if (_waited > StallSeconds)
            {
                Fail(EditorApplication.isPaused
                    ? "Play mode is paused, so the scenario cannot continue. Check Error Pause in the Unity Console."
                    : "The game stopped advancing frames.");
            }
        }

        static void OnPlayModeChanged(PlayModeStateChange state)
        {
            if (state == PlayModeStateChange.EnteredPlayMode && _job != null && _job.phase == Entering)
                StartRunner();

            if (state == PlayModeStateChange.EnteredEditMode)
            {
                ConsoleBuffer.EnsureSubscribed();
                RestoreRunInBackground();
                if (_job != null && _job.phase != Queued)
                    Fail("Play mode exited before the scenario finished.");
            }
        }

        static void StartRunner()
        {
            var scenario = AssetDatabase.LoadAssetAtPath<Scenario>(_job.assetPath);
            if (scenario == null)
            {
                Fail($"Scenario asset '{_job.assetPath}' is missing.");
                return;
            }

            // A paused editor never advances the scenario.
            if (EditorApplication.isPaused)
                EditorApplication.isPaused = false;
            KeepRunningInBackground();

            SetPhase(Running);
            _lastFrame = Time.frameCount;
            var id = _job.id;
            ScenarioRunner.Ensure().Begin(scenario, _job.seed, report =>
            {
                HarnessBridge.LastRunId = report.runId;
                if (_job == null || _job.id != id) return;
                Finish(new BridgeResponse
                {
                    id = id,
                    ok = true,
                    error = "",
                    resultJson = ReportWriter.SerializeReport(report)
                });
            });
        }

        /// <summary>
        /// Without this the game freezes whenever Unity is not the focused window, which is
        /// always the case while an agent works from another program.
        /// </summary>
        public static void KeepRunningInBackground()
        {
            if (Application.runInBackground) return;
            SessionState.SetBool(BackgroundKey, true);
            Application.runInBackground = true;
        }

        static void RestoreRunInBackground()
        {
            if (!SessionState.GetBool(BackgroundKey, false)) return;
            SessionState.EraseBool(BackgroundKey);
            Application.runInBackground = false;
        }

        static string PlayBlockedReason()
        {
            var errors = HarnessRefresh.CompileErrors();
            if (!EditorUtility.scriptCompilationFailed && errors.Count == 0)
                return "Unity refused to enter Play mode. Check the Unity Console.";
            return "Scripts do not compile, so Unity cannot enter Play mode. Run unity_refresh for the full list."
                   + (errors.Count > 0 ? " First error: " + errors[0] : "");
        }

        static void SetPhase(string phase)
        {
            _job.phase = phase;
            SessionState.SetString(JobKey, JsonUtility.ToJson(_job));
            ResetWait();
        }

        static void ResetWait()
        {
            _waited = 0;
            _lastTick = EditorApplication.timeSinceStartup;
        }

        static void Fail(string error)
        {
            if (ScenarioRunner.Instance != null)
                ScenarioRunner.Instance.Abort();
            Finish(new BridgeResponse { id = _job.id, ok = false, error = error, resultJson = "{}" });
        }

        static void Finish(BridgeResponse response)
        {
            _job = null;
            SessionState.EraseString(JobKey);
            // Play mode never started, so no EnteredEditMode event will do this.
            if (!EditorApplication.isPlaying && !EditorApplication.isPlayingOrWillChangePlaymode)
                RestoreRunInBackground();
            HarnessJobs.Complete(response);
        }
    }
}
