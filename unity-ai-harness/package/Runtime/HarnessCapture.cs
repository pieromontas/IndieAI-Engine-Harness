using System;
using System.Collections.Generic;
using System.IO;
using UnityEngine;

namespace IndieAI.Harness
{
    /// <summary>
    /// Renders the active (or named) camera into a RenderTexture and writes a PNG + state dump.
    /// Works in Play mode without stealing the Game view.
    /// </summary>
    public static class HarnessCapture
    {
        public static CaptureResult CaptureNow(string runId = null, string cameraName = null, int width = 0, int height = 0)
        {
            ConsoleBuffer.EnsureSubscribed();
            Heuristics.EnsureRecorders();

            if (string.IsNullOrEmpty(runId))
                runId = HarnessPaths.NewRunId();

            var runDir = HarnessPaths.EnsureRunDir(runId);
            var cam = ResolveCamera(cameraName);
            if (cam == null)
            {
                return new CaptureResult
                {
                    runId = runId,
                    imagePath = "",
                    cameraName = "",
                    width = 0,
                    height = 0,
                    actors = Array.Empty<ActorState>(),
                    metrics = new CaptureMetrics(),
                    violations = new[]
                    {
                        new HeuristicViolation
                        {
                            code = "no_camera",
                            severity = "error",
                            message = "No camera available for capture.",
                            implicatedAssets = Array.Empty<string>()
                        }
                    },
                    console = ConsoleBuffer.Snapshot("Warning")
                };
            }

            int w = width > 0 ? width : Math.Max(1, cam.pixelWidth);
            int h = height > 0 ? height : Math.Max(1, cam.pixelHeight);

            var rt = RenderTexture.GetTemporary(w, h, 24, RenderTextureFormat.ARGB32);
            var prev = cam.targetTexture;
            var prevActive = RenderTexture.active;

            Texture2D tex = null;
            Color32[] pixels = null;

            try
            {
                cam.targetTexture = rt;
                cam.Render();
                RenderTexture.active = rt;
                // No alpha: 2D cameras clear to alpha 0, which would make the background transparent.
                tex = new Texture2D(w, h, TextureFormat.RGB24, false);
                tex.ReadPixels(new Rect(0, 0, w, h), 0, 0);
                tex.Apply();
                pixels = tex.GetPixels32();
            }
            finally
            {
                cam.targetTexture = prev;
                RenderTexture.active = prevActive;
                RenderTexture.ReleaseTemporary(rt);
            }

            string imagePath = Path.Combine(runDir, "capture.png");
            File.WriteAllBytes(imagePath, tex.EncodeToPNG());
            if (Application.isPlaying)
                UnityEngine.Object.Destroy(tex);
            else
                UnityEngine.Object.DestroyImmediate(tex);

            var probes = UnityEngine.Object.FindObjectsOfType<HarnessProbe>();
            var planes = GeometryUtility.CalculateFrustumPlanes(cam);
            var actors = new ActorState[probes.Length];
            for (int i = 0; i < probes.Length; i++)
                actors[i] = probes[i].CaptureState(cam, planes);

            var metrics = Heuristics.SampleMetrics(pixels, actors);
            var violations = Heuristics.Evaluate(metrics, actors, probes, pixels);

            return new CaptureResult
            {
                runId = runId,
                imagePath = imagePath.Replace('\\', '/'),
                cameraName = cam.name,
                width = w,
                height = h,
                actors = actors,
                metrics = metrics,
                violations = violations,
                console = ConsoleBuffer.Snapshot("Warning")
            };
        }

        public static SceneDumpResult DumpScene()
        {
            var scene = UnityEngine.SceneManagement.SceneManager.GetActiveScene();
            var cam = Camera.main ?? UnityEngine.Object.FindObjectOfType<Camera>();
            Plane[] planes = cam != null ? GeometryUtility.CalculateFrustumPlanes(cam) : null;

            var probes = UnityEngine.Object.FindObjectsOfType<HarnessProbe>();
            var actors = new ActorState[probes.Length];
            for (int i = 0; i < probes.Length; i++)
                actors[i] = probes[i].CaptureState(cam, planes);

            var roots = scene.GetRootGameObjects();
            var rootNames = new string[roots.Length];
            for (int i = 0; i < roots.Length; i++)
                rootNames[i] = roots[i].name;

            return new SceneDumpResult
            {
                sceneName = scene.name,
                actors = actors,
                rootNames = rootNames
            };
        }

        /// <summary>The active camera with this GameObject name, or null.</summary>
        public static Camera FindCamera(string cameraName)
        {
            foreach (var c in UnityEngine.Object.FindObjectsOfType<Camera>())
                if (c != null && c.name == cameraName)
                    return c;
            return null;
        }

        public static string CameraNames()
        {
            var names = new List<string>();
            foreach (var c in UnityEngine.Object.FindObjectsOfType<Camera>())
                names.Add("'" + c.name + "'");
            return names.Count > 0 ? string.Join(", ", names) : "none";
        }

        static Camera ResolveCamera(string cameraName)
        {
            if (!string.IsNullOrEmpty(cameraName))
            {
                var named = FindCamera(cameraName);
                if (named != null) return named;
            }
            if (Camera.main != null) return Camera.main;
            return UnityEngine.Object.FindObjectOfType<Camera>();
        }
    }
}
