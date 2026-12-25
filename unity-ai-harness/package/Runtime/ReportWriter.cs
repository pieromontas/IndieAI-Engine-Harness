using System;
using System.Collections.Generic;
using System.Globalization;
using System.IO;
using System.Text;
using UnityEngine;

namespace IndieAI.Harness
{
    /// <summary>
    /// Emits ScenarioRunReport / CaptureResult JSON to AIHarness/runs/&lt;runId&gt;/.
    /// Uses hand-rolled JSON so we don't depend on Newtonsoft.
    /// </summary>
    public static class ReportWriter
    {
        public static string WriteReport(ScenarioRunReport report)
        {
            var dir = HarnessPaths.EnsureRunDir(report.runId);
            var path = Path.Combine(dir, "report.json");
            File.WriteAllText(path, SerializeReport(report), Encoding.UTF8);
            report.reportPath = path.Replace('\\', '/');
            // Rewrite with reportPath filled
            File.WriteAllText(path, SerializeReport(report), Encoding.UTF8);
            return report.reportPath;
        }

        public static string WriteCaptureSidecar(CaptureResult capture)
        {
            var dir = HarnessPaths.EnsureRunDir(capture.runId);
            var path = Path.Combine(dir, "capture.json");
            File.WriteAllText(path, JsonUtility.ToJson(capture, true), Encoding.UTF8);
            return path.Replace('\\', '/');
        }

        public static string SerializeReport(ScenarioRunReport r)
        {
            var sb = new StringBuilder(4096);
            sb.Append("{");
            Append(sb, "runId", r.runId); sb.Append(",");
            Append(sb, "scenarioId", r.scenarioId); sb.Append(",");
            Append(sb, "scenarioName", r.scenarioName); sb.Append(",");
            sb.Append("\"seed\":").Append(r.seed).Append(",");
            sb.Append("\"ok\":").Append(r.ok ? "true" : "false").Append(",");
            Append(sb, "error", r.error ?? ""); sb.Append(",");
            Append(sb, "startedAt", r.startedAt ?? ""); sb.Append(",");
            Append(sb, "finishedAt", r.finishedAt ?? ""); sb.Append(",");
            sb.Append("\"durationSeconds\":").Append(r.durationSeconds.ToString("R", CultureInfo.InvariantCulture)).Append(",");
            Append(sb, "reportPath", r.reportPath ?? ""); sb.Append(",");

            sb.Append("\"beats\":[");
            if (r.beats != null)
            {
                for (int i = 0; i < r.beats.Length; i++)
                {
                    if (i > 0) sb.Append(",");
                    AppendBeat(sb, r.beats[i]);
                }
            }
            sb.Append("],");

            sb.Append("\"finalMetrics\":");
            AppendMetrics(sb, r.finalMetrics);
            sb.Append(",");

            sb.Append("\"violations\":");
            AppendViolations(sb, r.violations);
            sb.Append(",");

            sb.Append("\"imagePaths\":");
            AppendStringArray(sb, r.imagePaths);
            sb.Append(",");

            sb.Append("\"implicatedAssets\":");
            AppendStringArray(sb, r.implicatedAssets);
            sb.Append(",");

            sb.Append("\"console\":");
            AppendConsole(sb, r.console);

            sb.Append("}");
            return sb.ToString();
        }

        static void AppendBeat(StringBuilder sb, BeatReport b)
        {
            if (b == null) { sb.Append("null"); return; }
            sb.Append("{");
            sb.Append("\"index\":").Append(b.index).Append(",");
            Append(sb, "type", b.type); sb.Append(",");
            Append(sb, "detail", b.detail ?? ""); sb.Append(",");
            sb.Append("\"elapsedSeconds\":").Append(b.elapsedSeconds.ToString("R", CultureInfo.InvariantCulture)).Append(",");
            Append(sb, "imagePath", b.imagePath ?? ""); sb.Append(",");
            sb.Append("\"violations\":");
            AppendViolations(sb, b.violations);
            sb.Append("}");
        }

        static void AppendMetrics(StringBuilder sb, CaptureMetrics m)
        {
            if (m == null) { sb.Append("null"); return; }
            sb.Append("{");
            sb.Append("\"meanLuminance\":").Append(m.meanLuminance.ToString("R", CultureInfo.InvariantCulture)).Append(",");
            sb.Append("\"magentaRatio\":").Append(m.magentaRatio.ToString("R", CultureInfo.InvariantCulture)).Append(",");
            sb.Append("\"frameTimeMs\":").Append(m.frameTimeMs.ToString("R", CultureInfo.InvariantCulture)).Append(",");
            sb.Append("\"drawCalls\":").Append(m.drawCalls).Append(",");
            sb.Append("\"triangles\":").Append(m.triangles).Append(",");
            sb.Append("\"probeCount\":").Append(m.probeCount).Append(",");
            sb.Append("\"visibleProbes\":").Append(m.visibleProbes);
            sb.Append("}");
        }

        static void AppendViolations(StringBuilder sb, HeuristicViolation[] v)
        {
            if (v == null) { sb.Append("[]"); return; }
            sb.Append("[");
            for (int i = 0; i < v.Length; i++)
            {
                if (i > 0) sb.Append(",");
                var x = v[i];
                sb.Append("{");
                Append(sb, "code", x.code); sb.Append(",");
                Append(sb, "severity", x.severity); sb.Append(",");
                Append(sb, "message", x.message); sb.Append(",");
                sb.Append("\"implicatedAssets\":");
                AppendStringArray(sb, x.implicatedAssets);
                sb.Append("}");
            }
            sb.Append("]");
        }

        static void AppendConsole(StringBuilder sb, ConsoleEntry[] entries)
        {
            if (entries == null) { sb.Append("[]"); return; }
            sb.Append("[");
            for (int i = 0; i < entries.Length; i++)
            {
                if (i > 0) sb.Append(",");
                var e = entries[i];
                sb.Append("{");
                Append(sb, "type", e.type); sb.Append(",");
                Append(sb, "message", e.message); sb.Append(",");
                Append(sb, "stackTrace", e.stackTrace ?? ""); sb.Append(",");
                sb.Append("\"timestamp\":").Append(e.timestamp.ToString("R", CultureInfo.InvariantCulture));
                sb.Append("}");
            }
            sb.Append("]");
        }

        static void AppendStringArray(StringBuilder sb, string[] arr)
        {
            if (arr == null) { sb.Append("[]"); return; }
            sb.Append("[");
            for (int i = 0; i < arr.Length; i++)
            {
                if (i > 0) sb.Append(",");
                sb.Append("\"").Append(JsonUtil.Escape(arr[i] ?? "")).Append("\"");
            }
            sb.Append("]");
        }

        static void Append(StringBuilder sb, string key, string value)
        {
            sb.Append("\"").Append(key).Append("\":\"").Append(JsonUtil.Escape(value ?? "")).Append("\"");
        }

        public static string[] CollectImplicated(IEnumerable<HeuristicViolation> violations)
        {
            var set = new HashSet<string>();
            if (violations == null) return Array.Empty<string>();
            foreach (var v in violations)
            {
                if (v?.implicatedAssets == null) continue;
                foreach (var a in v.implicatedAssets)
                    if (!string.IsNullOrEmpty(a)) set.Add(a);
            }
            var arr = new string[set.Count];
            set.CopyTo(arr);
            return arr;
        }
    }
}
