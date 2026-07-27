using System.Collections.Generic;
using Unity.Profiling;
using UnityEngine;

namespace IndieAI.Harness
{
    /// <summary>
    /// Cheap pixel / state checks run before escalating frames to a model.
    /// </summary>
    public static class Heuristics
    {
        const float BlackLuminanceThreshold = 0.02f;
        const float MagentaRatioThreshold = 0.005f;
        const float FrameTimeRegressionMs = 33.3f; // ~30fps hard floor for smoke

        static ProfilerRecorder _mainThreadTime;
        static ProfilerRecorder _drawCalls;
        static ProfilerRecorder _triangles;
        static bool _recordersReady;

        public static void EnsureRecorders()
        {
            if (_recordersReady) return;
            _mainThreadTime = ProfilerRecorder.StartNew(ProfilerCategory.Internal, "Main Thread", 15);
            _drawCalls = ProfilerRecorder.StartNew(ProfilerCategory.Render, "Draw Calls Count", 15);
            _triangles = ProfilerRecorder.StartNew(ProfilerCategory.Render, "Triangles Count", 15);
            _recordersReady = true;
        }

        public static CaptureMetrics SampleMetrics(Color32[] pixels, ActorState[] actors)
        {
            EnsureRecorders();

            float meanLum = 0f;
            float magenta = 0f;
            int n = pixels != null ? pixels.Length : 0;
            if (n > 0)
            {
                long lumAcc = 0;
                int magCount = 0;
                // Subsample for speed on large frames
                int step = Mathf.Max(1, n / 200000);
                int samples = 0;
                for (int i = 0; i < n; i += step)
                {
                    var c = pixels[i];
                    lumAcc += (c.r * 30 + c.g * 59 + c.b * 11);
                    // Classic Unity missing-shader magenta
                    if (c.r > 200 && c.b > 200 && c.g < 40) magCount++;
                    samples++;
                }
                meanLum = samples > 0 ? (lumAcc / (float)samples) / (255f * 100f) : 0f;
                magenta = samples > 0 ? magCount / (float)samples : 0f;
            }

            int visible = 0;
            if (actors != null)
            {
                foreach (var a in actors)
                    if (a != null && a.visible) visible++;
            }

            return new CaptureMetrics
            {
                meanLuminance = meanLum,
                magentaRatio = magenta,
                frameTimeMs = LastAverageMs(_mainThreadTime),
                drawCalls = (int)LastAverage(_drawCalls),
                triangles = (int)LastAverage(_triangles),
                probeCount = actors?.Length ?? 0,
                visibleProbes = visible
            };
        }

        public static HeuristicViolation[] Evaluate(
            CaptureMetrics metrics,
            ActorState[] actors,
            HarnessProbe[] probes,
            Color32[] pixels)
        {
            var list = new List<HeuristicViolation>();

            if (metrics.meanLuminance < BlackLuminanceThreshold)
            {
                list.Add(new HeuristicViolation
                {
                    code = "black_screen",
                    severity = "error",
                    message = $"Mean luminance {metrics.meanLuminance:F4} below {BlackLuminanceThreshold} — likely black screen / camera inside geometry.",
                    implicatedAssets = System.Array.Empty<string>()
                });
            }

            if (metrics.magentaRatio > MagentaRatioThreshold)
            {
                list.Add(new HeuristicViolation
                {
                    code = "magenta_pixels",
                    severity = "error",
                    message = $"Magenta pixel ratio {metrics.magentaRatio:P2} — missing shader / material.",
                    implicatedAssets = System.Array.Empty<string>()
                });
            }

            if (metrics.frameTimeMs > FrameTimeRegressionMs)
            {
                list.Add(new HeuristicViolation
                {
                    code = "frame_time",
                    severity = "warning",
                    message = $"Main-thread frame time {metrics.frameTimeMs:F1}ms exceeds {FrameTimeRegressionMs}ms.",
                    implicatedAssets = System.Array.Empty<string>()
                });
            }

            if (actors != null && probes != null)
            {
                var probeById = new Dictionary<string, HarnessProbe>();
                foreach (var p in probes)
                {
                    if (p != null) probeById[p.Id] = p;
                }

                foreach (var a in actors)
                {
                    if (a == null) continue;
                    probeById.TryGetValue(a.name, out var probe);
                    bool critical = probe == null || probe.critical;
                    float floorY = probe != null ? probe.floorY : -5f;

                    if (a.hasNaN)
                    {
                        list.Add(new HeuristicViolation
                        {
                            code = "nan_transform",
                            severity = "error",
                            message = $"Actor '{a.name}' has NaN/Inf transform at path {a.path}.",
                            implicatedAssets = new[] { a.path }
                        });
                    }

                    if (critical && a.position != null && a.position.y < floorY)
                    {
                        list.Add(new HeuristicViolation
                        {
                            code = "below_floor",
                            severity = "error",
                            message = $"Actor '{a.name}' Y={a.position.y:F2} is below floorY={floorY}.",
                            implicatedAssets = new[] { a.path }
                        });
                    }

                    if (critical && !a.visible)
                    {
                        list.Add(new HeuristicViolation
                        {
                            code = "offscreen",
                            severity = "warning",
                            message = $"Critical actor '{a.name}' is outside the camera frustum.",
                            implicatedAssets = new[] { a.path }
                        });
                    }
                }
            }

            // UI overlap (RectTransform axis-aligned)
            var uiRects = CollectUiRects();
            for (int i = 0; i < uiRects.Count; i++)
            {
                for (int j = i + 1; j < uiRects.Count; j++)
                {
                    if (uiRects[i].rect.Overlaps(uiRects[j].rect))
                    {
                        list.Add(new HeuristicViolation
                        {
                            code = "ui_overlap",
                            severity = "warning",
                            message = $"UI elements overlap: '{uiRects[i].name}' and '{uiRects[j].name}'.",
                            implicatedAssets = new[] { uiRects[i].name, uiRects[j].name }
                        });
                    }
                }
            }

            return list.ToArray();
        }

        struct UiRect
        {
            public string name;
            public Rect rect;
        }

        static List<UiRect> CollectUiRects()
        {
            var result = new List<UiRect>();
            var canvases = Object.FindObjectsOfType<Canvas>();
            foreach (var canvas in canvases)
            {
                if (canvas == null || !canvas.isActiveAndEnabled) continue;
                var rts = canvas.GetComponentsInChildren<RectTransform>(false);
                foreach (var rt in rts)
                {
                    if (rt == canvas.transform) continue;
                    if (!rt.gameObject.activeInHierarchy) continue;
                    // Skip pure layout containers with zero size children-only
                    var corners = new Vector3[4];
                    rt.GetWorldCorners(corners);
                    float minX = Mathf.Min(corners[0].x, corners[2].x);
                    float maxX = Mathf.Max(corners[0].x, corners[2].x);
                    float minY = Mathf.Min(corners[0].y, corners[2].y);
                    float maxY = Mathf.Max(corners[0].y, corners[2].y);
                    var r = new Rect(minX, minY, maxX - minX, maxY - minY);
                    if (r.width < 4 || r.height < 4) continue;
                    // Only flag elements that look like UI graphics (avoid hard UI assembly dependency)
                    if (!HasUiGraphic(rt)) continue;
                    result.Add(new UiRect { name = rt.name, rect = r });
                }
            }
            return result;
        }

        static bool HasUiGraphic(Component c)
        {
            var comps = c.GetComponents<Component>();
            foreach (var x in comps)
            {
                if (x == null) continue;
                var n = x.GetType().Name;
                if (n == "Image" || n == "Text" || n == "RawImage" || n == "TextMeshProUGUI" || n == "TMP_Text")
                    return true;
                if (x.GetType().BaseType != null && x.GetType().BaseType.Name == "Graphic")
                    return true;
            }
            return false;
        }

        static float LastAverageMs(ProfilerRecorder recorder)
        {
            if (!_recordersReady || !recorder.Valid || recorder.Count == 0) return 0f;
            long sum = 0;
            int count = recorder.Count;
            for (int i = 0; i < count; i++)
                sum += recorder.GetSample(i).Value;
            // Main Thread is in nanoseconds
            return (sum / (float)count) / 1_000_000f;
        }

        static long LastAverage(ProfilerRecorder recorder)
        {
            if (!_recordersReady || !recorder.Valid || recorder.Count == 0) return 0;
            long sum = 0;
            int count = recorder.Count;
            for (int i = 0; i < count; i++)
                sum += recorder.GetSample(i).Value;
            return sum / count;
        }
    }
}
