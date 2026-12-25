using System;
using System.Collections.Generic;
using IndieAI.Harness;
using UnityEditor;
using UnityEditor.Compilation;
using UnityEngine;

namespace IndieAI.Harness.Editor
{
    /// <summary>
    /// AssetDatabase.Refresh plus script compilation, advanced one editor tick at a time.
    /// The compiler needs the main thread, so nothing here may block it.
    /// </summary>
    public static class HarnessRefresh
    {
        const string JobKey = "IndieAI.Harness.RefreshJob";
        const string ErrorsKey = "IndieAI.Harness.CompileErrors";
        const double SettleSeconds = 0.25;

        [Serializable]
        class Job
        {
            public string id;
            public double startedAt;       // EditorApplication.timeSinceStartup survives reloads
            public double refreshedUnix;
            public bool refreshed;         // AssetDatabase.Refresh has been called
            public bool stoppedPlay;
            public bool scriptsReloaded;
            public bool recompileRequested;
            public List<string> importErrors = new List<string>(); // the console is lost on reload
        }

        [Serializable]
        class ErrorList
        {
            public List<string> messages = new List<string>();
        }

        static Job _job;
        static double _idleSince = -1;

        public static bool IsRunning => _job != null;

        /// <summary>Called once per domain load.</summary>
        public static void Initialize()
        {
            CompilationPipeline.compilationStarted -= OnCompilationStarted;
            CompilationPipeline.compilationStarted += OnCompilationStarted;
            CompilationPipeline.assemblyCompilationFinished -= OnAssemblyCompiled;
            CompilationPipeline.assemblyCompilationFinished += OnAssemblyCompiled;
            AssemblyReloadEvents.beforeAssemblyReload -= KeepImportErrors;
            AssemblyReloadEvents.beforeAssemblyReload += KeepImportErrors;

            var json = SessionState.GetString(JobKey, "");
            if (string.IsNullOrEmpty(json)) return;
            _job = JsonUtility.FromJson<Job>(json);
            if (_job.refreshed)
            {
                _job.scriptsReloaded = true;
                Save();
            }
        }

        public static void Begin(string id, Action<BridgeResponse> reply)
        {
            // Refreshing twice is harmless, so a newer request takes over from an abandoned one.
            if (_job != null)
                Fail("Replaced by a newer refresh request.");

            HarnessJobs.Begin(id, reply);
            _job = new Job
            {
                id = id,
                startedAt = EditorApplication.timeSinceStartup
            };
            Save();
            Tick();
        }

        public static void Tick()
        {
            if (_job == null) return;

            if (!_job.refreshed)
            {
                // Reloading scripts under a running game loses its state, and some editor
                // preferences postpone compilation until Play mode ends.
                if (EditorApplication.isPlayingOrWillChangePlaymode || EditorApplication.isPlaying)
                {
                    if (!_job.stoppedPlay)
                    {
                        _job.stoppedPlay = true;
                        Save();
                        EditorApplication.isPlaying = false;
                    }
                    return;
                }

                _job.refreshed = true;
                _job.refreshedUnix = DateTimeOffset.UtcNow.ToUnixTimeMilliseconds() / 1000.0;
                _idleSince = -1;
                Save(); // before Refresh, which may reload the domain
                AssetDatabase.Refresh();
                return;
            }

            if (EditorApplication.isCompiling || EditorApplication.isUpdating)
            {
                _idleSince = -1;
                return;
            }

            // Compilation can start a tick or two after Refresh returns.
            double now = EditorApplication.timeSinceStartup;
            if (_idleSince < 0) _idleSince = now;
            if (now - _idleSince < SettleSeconds) return;

            bool failed = EditorUtility.scriptCompilationFailed;
            var errors = failed ? CompileErrors() : new List<string>();

            // The messages predate this session (scripts were already broken when Unity started).
            if (failed && errors.Count == 0 && !_job.recompileRequested)
            {
                _job.recompileRequested = true;
                _idleSince = -1;
                Save();
                CompilationPipeline.RequestScriptCompilation();
                return;
            }

            if (failed && errors.Count == 0)
                errors.Add("Scripts do not compile. Unity did not report the messages; check the Unity Console.");

            KeepImportErrors();
            foreach (var message in _job.importErrors)
                if (!errors.Contains(message)) errors.Add(message);

            var result = new RefreshResult
            {
                compiled = !failed,
                hasErrors = failed || errors.Count > 0,
                errors = errors.ToArray(),
                waitSeconds = (float)(now - _job.startedAt),
                stoppedPlay = _job.stoppedPlay,
                scriptsReloaded = _job.scriptsReloaded
            };
            Finish(new BridgeResponse { id = _job.id, ok = true, error = "", resultJson = JsonUtility.ToJson(result) });
        }

        /// <summary>Import problems (shaders, models) are logged rather than reported by the compiler.</summary>
        static void KeepImportErrors()
        {
            if (_job == null || !_job.refreshed) return;
            foreach (var e in ConsoleBuffer.Snapshot("Error", _job.refreshedUnix))
                if (!_job.importErrors.Contains(e.message)) _job.importErrors.Add(e.message);
            Save();
        }

        /// <summary>Errors from the most recent script compilation, or empty.</summary>
        public static List<string> CompileErrors()
        {
            var json = SessionState.GetString(ErrorsKey, "");
            return string.IsNullOrEmpty(json)
                ? new List<string>()
                : JsonUtility.FromJson<ErrorList>(json).messages;
        }

        static void OnCompilationStarted(object context)
        {
            SessionState.EraseString(ErrorsKey);
        }

        static void OnAssemblyCompiled(string assemblyPath, CompilerMessage[] messages)
        {
            var list = new ErrorList { messages = CompileErrors() };
            int before = list.messages.Count;
            foreach (var m in messages)
                if (m.type == CompilerMessageType.Error && !list.messages.Contains(m.message))
                    list.messages.Add(m.message);
            if (list.messages.Count > before)
                SessionState.SetString(ErrorsKey, JsonUtility.ToJson(list));
        }

        static void Fail(string error)
        {
            Finish(new BridgeResponse { id = _job.id, ok = false, error = error, resultJson = "{}" });
        }

        static void Finish(BridgeResponse response)
        {
            _job = null;
            SessionState.EraseString(JobKey);
            HarnessJobs.Complete(response);
        }

        static void Save()
        {
            SessionState.SetString(JobKey, JsonUtility.ToJson(_job));
        }
    }
}
