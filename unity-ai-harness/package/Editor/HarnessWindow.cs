using IndieAI.Harness;
using UnityEditor;
using UnityEngine;

namespace IndieAI.Harness.Editor
{
    public class HarnessWindow : EditorWindow
    {
        [MenuItem("Window/IndieAI/AI Harness")]
        [MenuItem("Window/AI/AI Harness", false, 2000)]
        [MenuItem("Tools/AI Harness")]
        public static void Open()
        {
            var win = GetWindow<HarnessWindow>();
            win.titleContent = new GUIContent("AI Harness");
            win.minSize = new Vector2(280, 180);
            win.Show();
        }

        void OnEnable()
        {
            EditorApplication.update += Repaint;
        }

        void OnDisable()
        {
            EditorApplication.update -= Repaint;
        }

        void OnGUI()
        {
            EditorGUILayout.Space(8);
            EditorGUILayout.LabelField("Unity AI Harness", EditorStyles.boldLabel);
            EditorGUILayout.Space(4);

            var listening = HarnessBridge.IsListening;
            var statusColor = listening ? new Color(0.3f, 0.85f, 0.4f) : new Color(0.9f, 0.35f, 0.3f);
            var prev = GUI.color;
            GUI.color = statusColor;
            EditorGUILayout.LabelField(listening
                ? $"Connected — port {HarnessBridge.Port}"
                : "Not listening");
            GUI.color = prev;

            if (!string.IsNullOrEmpty(HarnessBridge.LastError))
                EditorGUILayout.HelpBox(HarnessBridge.LastError, MessageType.Warning);

            EditorGUILayout.LabelField("Clients", HarnessBridge.ClientCount.ToString());
            EditorGUILayout.LabelField("Play Mode", EditorApplication.isPlaying ? "Playing" : "Edit");
            EditorGUILayout.LabelField("Compiling", EditorApplication.isCompiling ? "Yes" : "No");
            EditorGUILayout.LabelField("Last Run", string.IsNullOrEmpty(HarnessBridge.LastRunId) ? "—" : HarnessBridge.LastRunId);

            EditorGUILayout.Space(8);

            EditorGUI.BeginChangeCheck();
            int port = EditorGUILayout.IntField("Port", HarnessBridge.Port);
            if (EditorGUI.EndChangeCheck() && port > 0 && port < 65536)
            {
                EditorPrefs.SetInt("IndieAI.Harness.Port", port);
            }

            EditorGUILayout.BeginHorizontal();
            if (GUILayout.Button("Restart Bridge"))
                HarnessBridge.Restart();
            if (GUILayout.Button("Capture Now"))
            {
                if (!Application.isPlaying && !EditorApplication.isPlaying)
                    Debug.LogWarning("[AIHarness] Capture works best in Play mode with an active camera.");
                var result = HarnessCapture.CaptureNow();
                ReportWriter.WriteCaptureSidecar(result);
                HarnessBridge.LastRunId = result.runId;
                Debug.Log($"[AIHarness] Captured → {result.imagePath} (violations: {result.violations?.Length ?? 0})");
            }
            EditorGUILayout.EndHorizontal();

            EditorGUILayout.Space(8);
            EditorGUILayout.HelpBox(
                "Tip: Project Settings → Editor → Enter Play Mode Options → disable Reload Domain for fast scenario runs.\n" +
                "Point Cursor / Antigravity MCP at this port (default 8787).",
                MessageType.Info);
        }
    }
}
