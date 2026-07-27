using System;
using System.Collections.Generic;
using UnityEngine;

namespace IndieAI.Harness
{
    public enum ScenarioBeatType
    {
        Wait,
        Input,
        Capture,
        WaitFrames
    }

    [Serializable]
    public class ScenarioBeat
    {
        public ScenarioBeatType type = ScenarioBeatType.Wait;

        [Tooltip("Seconds to wait (Wait) or hold input (Input).")]
        public float duration = 0.5f;

        [Tooltip("Frame count for WaitFrames.")]
        public int frames = 1;

        [Tooltip("Input action name for Input beats (e.g. Attack, MoveForward, Jump).")]
        public string action;

        [Tooltip("Optional label written into the beat report.")]
        public string label;
    }

    /// <summary>
    /// Deterministic playbook: scene, seed, and ordered beats.
    /// Create via Assets → Create → IndieAI → Harness Scenario.
    /// </summary>
    [CreateAssetMenu(fileName = "Scenario", menuName = "IndieAI/Harness Scenario", order = 0)]
    public class Scenario : ScriptableObject
    {
        [Tooltip("Stable id used by unity_run_scenario / unity_list_scenarios.")]
        public string scenarioId;

        public string displayName;

        [Tooltip("Scene name to load (must be in Build Settings). Leave empty to keep current scene.")]
        public string sceneName;

        [Tooltip("Default RNG seed. Overrideable per run.")]
        public int defaultSeed = 42;

        [Tooltip("Fixed timestep for deterministic capture (seconds).")]
        public float captureDeltaTime = 1f / 60f;

        public List<ScenarioBeat> beats = new List<ScenarioBeat>();

        public string Id => string.IsNullOrEmpty(scenarioId) ? name : scenarioId;
        public string DisplayName => string.IsNullOrEmpty(displayName) ? name : displayName;
    }
}
