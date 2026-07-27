using System;
using System.IO;
using UnityEngine;

namespace IndieAI.Harness
{
    public static class HarnessPaths
    {
        public static string ProjectRoot
        {
            get
            {
                // Application.dataPath is <project>/Assets
                return Path.GetFullPath(Path.Combine(Application.dataPath, ".."));
            }
        }

        public static string RunsRoot => Path.Combine(ProjectRoot, "AIHarness", "runs");
        public static string BaselinesRoot => Path.Combine(ProjectRoot, "AIHarness", "baselines");

        public static string NewRunId()
        {
            return DateTime.UtcNow.ToString("yyyyMMdd-HHmmss") + "-" + Guid.NewGuid().ToString("N").Substring(0, 6);
        }

        public static string EnsureRunDir(string runId)
        {
            var dir = Path.Combine(RunsRoot, runId);
            Directory.CreateDirectory(dir);
            return dir;
        }

        public static string EnsureBaselinesDir()
        {
            Directory.CreateDirectory(BaselinesRoot);
            return BaselinesRoot;
        }
    }
}
