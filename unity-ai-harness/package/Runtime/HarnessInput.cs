using System.Collections.Generic;
using UnityEngine;

namespace IndieAI.Harness
{
    /// <summary>
    /// Scripted input queue. Host games should poll <see cref="IsActive"/> /
    /// <see cref="GetAxis"/> from their own input layer, or use the legacy
    /// Input fallbacks exposed here for simple prototypes.
    /// </summary>
    public static class HarnessInput
    {
        class HeldAction
        {
            public string action;
            public float remaining;
            public float value;
        }

        static readonly List<HeldAction> Held = new List<HeldAction>();
        static readonly HashSet<string> PressedThisFrame = new HashSet<string>();
        static readonly object Gate = new object();

        public static void Queue(string action, float duration, float value = 1f)
        {
            if (string.IsNullOrEmpty(action)) return;
            lock (Gate)
            {
                Held.Add(new HeldAction
                {
                    action = action,
                    remaining = Mathf.Max(0.016f, duration),
                    value = value
                });
                PressedThisFrame.Add(action);
            }
        }

        public static void Tick(float dt)
        {
            lock (Gate)
            {
                PressedThisFrame.Clear();
                for (int i = Held.Count - 1; i >= 0; i--)
                {
                    Held[i].remaining -= dt;
                    if (Held[i].remaining <= 0f)
                        Held.RemoveAt(i);
                }
            }
        }

        /// <summary>Lets go of an action before its hold time runs out.</summary>
        public static void Release(string action)
        {
            lock (Gate)
            {
                Held.RemoveAll(h => h.action == action);
                PressedThisFrame.Remove(action);
            }
        }

        public static bool IsActive(string action)
        {
            lock (Gate)
            {
                foreach (var h in Held)
                    if (h.action == action) return true;
                return false;
            }
        }

        public static bool GetButtonDown(string action)
        {
            lock (Gate) return PressedThisFrame.Contains(action);
        }

        public static float GetAxis(string action)
        {
            lock (Gate)
            {
                float v = 0f;
                foreach (var h in Held)
                    if (h.action == action) v = h.value;
                return v;
            }
        }

        public static void Clear()
        {
            lock (Gate)
            {
                Held.Clear();
                PressedThisFrame.Clear();
            }
        }
    }
}
