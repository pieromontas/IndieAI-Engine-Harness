using UnityEngine;

namespace IndieAI.Harness
{
    /// <summary>
    /// Tag actors the harness should track. Keeps the package generic —
    /// no assumptions about host project class names.
    /// </summary>
    [DisallowMultipleComponent]
    [AddComponentMenu("IndieAI/Harness Probe")]
    public class HarnessProbe : MonoBehaviour
    {
        [Tooltip("Stable id used in reports. Defaults to GameObject name.")]
        public string probeId;

        [Tooltip("Optional tags surfaced in ActorState.tags.")]
        public string[] tags = System.Array.Empty<string>();

        [Tooltip("If true, off-screen or below-floor positions trip heuristics.")]
        public bool critical = true;

        [Tooltip("World Y below which the actor is considered fallen through the floor.")]
        public float floorY = -5f;

        public string Id => string.IsNullOrEmpty(probeId) ? gameObject.name : probeId;

        public ActorState CaptureState(Camera cam, Plane[] frustumPlanes)
        {
            var t = transform;
            var renderer = GetComponentInChildren<Renderer>();
            var animator = GetComponentInChildren<Animator>();

            var pos = t.position;
            bool hasNaN = float.IsNaN(pos.x) || float.IsNaN(pos.y) || float.IsNaN(pos.z)
                          || float.IsInfinity(pos.x) || float.IsInfinity(pos.y) || float.IsInfinity(pos.z);

            Rect screenRect = default;
            bool visible = false;

            if (renderer != null && cam != null)
            {
                var bounds = renderer.bounds;
                visible = frustumPlanes == null || GeometryUtility.TestPlanesAABB(frustumPlanes, bounds);
                screenRect = ScreenBounds(cam, bounds);
            }
            else if (cam != null)
            {
                var sp = cam.WorldToScreenPoint(pos);
                visible = sp.z > 0 && sp.x >= 0 && sp.x <= cam.pixelWidth && sp.y >= 0 && sp.y <= cam.pixelHeight;
                screenRect = new Rect(sp.x - 8, sp.y - 8, 16, 16);
            }

            string animState = "";
            float animTime = 0f;
            if (animator != null && animator.isActiveAndEnabled && animator.runtimeAnimatorController != null)
            {
                var info = animator.GetCurrentAnimatorStateInfo(0);
                animState = info.IsName("") ? info.shortNameHash.ToString() : HashToName(animator, info.shortNameHash);
                // Prefer readable name when available via clip
                if (animator.GetCurrentAnimatorClipInfoCount(0) > 0)
                {
                    var clips = animator.GetCurrentAnimatorClipInfo(0);
                    if (clips.Length > 0 && clips[0].clip != null)
                        animState = clips[0].clip.name;
                }
                animTime = info.normalizedTime;
            }

            return new ActorState
            {
                name = Id,
                path = GetPath(t),
                position = new Vec3Dto(pos),
                rotationEuler = new Vec3Dto(t.rotation.eulerAngles),
                screenRect = new RectDto(screenRect),
                animState = animState,
                animNormalizedTime = animTime,
                visible = visible,
                hasNaN = hasNaN,
                tags = tags ?? System.Array.Empty<string>()
            };
        }

        static string HashToName(Animator animator, int shortNameHash)
        {
            return shortNameHash.ToString();
        }

        static string GetPath(Transform t)
        {
            var stack = new System.Collections.Generic.List<string>();
            while (t != null)
            {
                stack.Add(t.name);
                t = t.parent;
            }
            stack.Reverse();
            return string.Join("/", stack);
        }

        public static Rect ScreenBounds(Camera cam, Bounds bounds)
        {
            var corners = new Vector3[8];
            var e = bounds.extents;
            var c = bounds.center;
            corners[0] = c + new Vector3(-e.x, -e.y, -e.z);
            corners[1] = c + new Vector3(e.x, -e.y, -e.z);
            corners[2] = c + new Vector3(-e.x, e.y, -e.z);
            corners[3] = c + new Vector3(e.x, e.y, -e.z);
            corners[4] = c + new Vector3(-e.x, -e.y, e.z);
            corners[5] = c + new Vector3(e.x, -e.y, e.z);
            corners[6] = c + new Vector3(-e.x, e.y, e.z);
            corners[7] = c + new Vector3(e.x, e.y, e.z);

            float minX = float.MaxValue, minY = float.MaxValue;
            float maxX = float.MinValue, maxY = float.MinValue;
            bool any = false;

            for (int i = 0; i < 8; i++)
            {
                var sp = cam.WorldToScreenPoint(corners[i]);
                if (sp.z < 0) continue;
                any = true;
                if (sp.x < minX) minX = sp.x;
                if (sp.y < minY) minY = sp.y;
                if (sp.x > maxX) maxX = sp.x;
                if (sp.y > maxY) maxY = sp.y;
            }

            if (!any) return new Rect(0, 0, 0, 0);
            return new Rect(minX, minY, maxX - minX, maxY - minY);
        }
    }
}
