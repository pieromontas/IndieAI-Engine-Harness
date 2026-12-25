using System;
using System.Collections.Generic;

namespace IndieAI.Harness
{
    /// <summary>
    /// Wire protocol DTOs shared by the Editor bridge and (conceptually) the MCP client.
    /// Serialized as length-prefixed JSON over TCP.
    /// </summary>
    [Serializable]
    public class BridgeRequest
    {
        public string id;
        public string method;
        public string paramsJson;
    }

    [Serializable]
    public class BridgeResponse
    {
        public string id;
        public bool ok;
        public string error;
        public string resultJson;
    }

    [Serializable]
    public class Vec3Dto
    {
        public float x;
        public float y;
        public float z;

        public Vec3Dto() { }

        public Vec3Dto(UnityEngine.Vector3 v)
        {
            x = v.x;
            y = v.y;
            z = v.z;
        }
    }

    [Serializable]
    public class RectDto
    {
        public float x;
        public float y;
        public float width;
        public float height;

        public RectDto() { }

        public RectDto(UnityEngine.Rect r)
        {
            x = r.x;
            y = r.y;
            width = r.width;
            height = r.height;
        }
    }

    [Serializable]
    public class ActorState
    {
        public string name;
        public string path;
        public Vec3Dto position;
        public Vec3Dto rotationEuler;
        public RectDto screenRect;
        public string animState;
        public float animNormalizedTime;
        public bool visible;
        public bool hasNaN;
        public string[] tags;
    }

    [Serializable]
    public class ConsoleEntry
    {
        public string type;
        public string message;
        public string stackTrace;
        public double timestamp;
    }

    [Serializable]
    public class HeuristicViolation
    {
        public string code;
        public string severity;
        public string message;
        public string[] implicatedAssets;
    }

    [Serializable]
    public class CaptureMetrics
    {
        public float meanLuminance;
        public float magentaRatio;
        public float frameTimeMs;
        public int drawCalls;
        public int triangles;
        public int probeCount;
        public int visibleProbes;
    }

    [Serializable]
    public class CaptureResult
    {
        public string runId;
        public string imagePath;
        public string cameraName;
        public int width;
        public int height;
        public ActorState[] actors;
        public CaptureMetrics metrics;
        public HeuristicViolation[] violations;
        public ConsoleEntry[] console;
    }

    [Serializable]
    public class StatusResult
    {
        public bool connected;
        public string unityVersion;
        public bool isPlaying;
        public bool isPaused;
        public bool isCompiling;
        public string currentScene;
        public int port;
        public int clientCount;
        public string lastRunId;
    }

    [Serializable]
    public class SceneDumpResult
    {
        public string sceneName;
        public ActorState[] actors;
        public string[] rootNames;
    }

    [Serializable]
    public class ConsoleResult
    {
        public ConsoleEntry[] entries;
    }

    [Serializable]
    public class RefreshResult
    {
        public bool compiled;
        public bool hasErrors;
        public string[] errors;
        public float waitSeconds;
        public bool stoppedPlay;
        public bool scriptsReloaded;
    }

    /// <summary>Answer to "job_result": what became of an earlier request.</summary>
    [Serializable]
    public class JobResult
    {
        public string state; // "running", "done" or "unknown"
        public string responseJson; // the BridgeResponse, once done
        public string session; // identifies this run of the Editor
    }

    [Serializable]
    public class ScenarioListItem
    {
        public string id;
        public string name;
        public string scene;
        public int beatCount;
        public string assetPath;
    }

    [Serializable]
    public class ScenarioListResult
    {
        public ScenarioListItem[] scenarios;
    }

    [Serializable]
    public class BeatReport
    {
        public int index;
        public string type;
        public string detail;
        public float elapsedSeconds;
        public string imagePath;
        public HeuristicViolation[] violations;
    }

    [Serializable]
    public class ScenarioRunReport
    {
        public string runId;
        public string scenarioId;
        public string scenarioName;
        public int seed;
        public bool ok;
        public string error;
        public string startedAt;
        public string finishedAt;
        public float durationSeconds;
        public BeatReport[] beats;
        public CaptureMetrics finalMetrics;
        public HeuristicViolation[] violations;
        public string[] imagePaths;
        public string[] implicatedAssets;
        public string reportPath;
        public ConsoleEntry[] console;
    }

    [Serializable]
    public class InputResult
    {
        public bool queued;
        public string action;
        public float duration;
    }

    [Serializable]
    public class CompareBaselineResult
    {
        public string baselinePath;
        public string candidatePath;
        public float ssim;
        public float phashDistance;
        public bool passed;
        public float ssimThreshold;
        public string diffImagePath;
    }

    [Serializable]
    public class StopPlayResult
    {
        public bool wasPlaying;
        public bool isPlaying;
        public bool clearedDeferred;
    }

    /// <summary>Tiny JSON helpers that avoid JsonUtility's List&lt;T&gt; limitations.</summary>
    public static class JsonUtil
    {
        public static string Escape(string s)
        {
            if (s == null) return "";
            var sb = new System.Text.StringBuilder(s.Length + 16);
            foreach (char c in s)
            {
                switch (c)
                {
                    case '\\': sb.Append("\\\\"); break;
                    case '"': sb.Append("\\\""); break;
                    case '\n': sb.Append("\\n"); break;
                    case '\r': sb.Append("\\r"); break;
                    case '\t': sb.Append("\\t"); break;
                    default:
                        // Other control characters (such as ANSI colour codes) are not valid JSON.
                        if (c < ' ') sb.Append("\\u").Append(((int)c).ToString("x4"));
                        else sb.Append(c);
                        break;
                }
            }
            return sb.ToString();
        }

        public static string WrapArray<T>(IList<T> items, Func<T, string> serializeOne)
        {
            if (items == null || items.Count == 0) return "[]";
            var parts = new string[items.Count];
            for (int i = 0; i < items.Count; i++)
                parts[i] = serializeOne(items[i]);
            return "[" + string.Join(",", parts) + "]";
        }
    }
}
