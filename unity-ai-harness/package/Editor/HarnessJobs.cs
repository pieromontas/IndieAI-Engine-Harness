using System;
using System.Collections.Generic;
using UnityEditor;
using UnityEngine;

namespace IndieAI.Harness.Editor
{
    /// <summary>
    /// Remembers long requests (refresh, run_scenario) across domain reloads.
    /// A reload drops every TCP connection and static field, so the client reconnects
    /// and asks for the answer by request id through the "job_result" method.
    /// </summary>
    public static class HarnessJobs
    {
        const string StoreKey = "IndieAI.Harness.Jobs";
        const string SessionKey = "IndieAI.Harness.Session";
        const int Keep = 8;

        [Serializable]
        class Entry
        {
            public string id;
            public bool done;
            public string responseJson;
        }

        [Serializable]
        class Store
        {
            public List<Entry> entries = new List<Entry>();
        }

        static readonly Dictionary<string, Action<BridgeResponse>> Replies =
            new Dictionary<string, Action<BridgeResponse>>();

        public static void Begin(string id, Action<BridgeResponse> reply)
        {
            var store = Load();
            store.entries.RemoveAll(e => e.id == id);
            store.entries.Add(new Entry { id = id, done = false, responseJson = "" });
            while (store.entries.Count > Keep)
                store.entries.RemoveAt(0);
            Save(store);
            if (reply != null) Replies[id] = reply;
        }

        public static void Complete(BridgeResponse response)
        {
            var store = Load();
            var entry = store.entries.Find(e => e.id == response.id);
            if (entry != null)
            {
                entry.done = true;
                entry.responseJson = JsonUtility.ToJson(response);
                Save(store);
            }

            if (Replies.TryGetValue(response.id, out var reply))
            {
                Replies.Remove(response.id);
                reply(response);
            }
        }

        public static JobResult Lookup(string id)
        {
            var entry = Load().entries.Find(e => e.id == id);
            if (entry == null) return new JobResult { state = "unknown", responseJson = "", session = SessionId() };
            return new JobResult
            {
                session = SessionId(),
                state = entry.done ? "done" : "running",
                responseJson = entry.responseJson ?? ""
            };
        }

        /// <summary>Stays the same across domain reloads, changes when the Editor restarts.</summary>
        static string SessionId()
        {
            var id = SessionState.GetString(SessionKey, "");
            if (id.Length > 0) return id;
            id = Guid.NewGuid().ToString("N");
            SessionState.SetString(SessionKey, id);
            return id;
        }

        static Store Load()
        {
            var json = SessionState.GetString(StoreKey, "");
            return string.IsNullOrEmpty(json) ? new Store() : JsonUtility.FromJson<Store>(json);
        }

        static void Save(Store store)
        {
            SessionState.SetString(StoreKey, JsonUtility.ToJson(store));
        }
    }
}
