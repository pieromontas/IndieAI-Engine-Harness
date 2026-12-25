using System;
using System.Collections.Generic;
using UnityEngine;

namespace IndieAI.Harness
{
    /// <summary>
    /// Ring buffer of Unity console messages, started from Runtime or Editor.
    /// </summary>
    public static class ConsoleBuffer
    {
        const int Capacity = 500;
        static readonly object Gate = new object();
        static readonly List<ConsoleEntry> Entries = new List<ConsoleEntry>(Capacity);

        public static void EnsureSubscribed()
        {
            // Unity drops this subscription when Play mode ends, so a "done once" flag would lie.
            Application.logMessageReceivedThreaded -= OnLog;
            Application.logMessageReceivedThreaded += OnLog;
        }

        public static void Clear()
        {
            lock (Gate) Entries.Clear();
        }

        static void OnLog(string condition, string stackTrace, LogType type)
        {
            var entry = new ConsoleEntry
            {
                type = type.ToString(),
                message = condition ?? "",
                stackTrace = stackTrace ?? "",
                timestamp = DateTimeOffset.UtcNow.ToUnixTimeMilliseconds() / 1000.0
            };

            lock (Gate)
            {
                if (Entries.Count >= Capacity)
                    Entries.RemoveAt(0);
                Entries.Add(entry);
            }
        }

        public static ConsoleEntry[] Snapshot(string minSeverity = null, double sinceTimestamp = 0)
        {
            EnsureSubscribed();
            lock (Gate)
            {
                var list = new List<ConsoleEntry>();
                foreach (var e in Entries)
                {
                    if (e.timestamp < sinceTimestamp) continue;
                    if (!PassesSeverity(e.type, minSeverity)) continue;
                    list.Add(e);
                }
                return list.ToArray();
            }
        }

        static bool PassesSeverity(string type, string minSeverity)
        {
            if (string.IsNullOrEmpty(minSeverity)) return true;
            int rank = Rank(type);
            int min = Rank(minSeverity);
            return rank >= min;
        }

        static int Rank(string type)
        {
            switch ((type ?? "").ToLowerInvariant())
            {
                case "log":
                case "info": return 0;
                case "warning": return 1;
                case "error":
                case "assert": return 2;
                case "exception": return 3;
                default: return 0;
            }
        }
    }
}
