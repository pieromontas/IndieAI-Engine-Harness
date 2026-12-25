using System;
using System.Collections.Concurrent;
using System.Collections.Generic;
using System.IO;
using System.Net;
using System.Net.Sockets;
using System.Text;
using System.Threading;
using System.Threading.Tasks;
using IndieAI.Harness;
using UnityEditor;
using UnityEngine;

namespace IndieAI.Harness.Editor
{
    /// <summary>
    /// TCP server living in the Unity Editor. Survives MCP process restarts.
    /// Re-arms after every domain reload via [InitializeOnLoad].
    /// Requests are deserialized off-thread, queued, and executed on the main thread.
    /// Framing: 4-byte big-endian length + UTF-8 JSON body.
    /// </summary>
    [InitializeOnLoad]
    public static class HarnessBridge
    {
        public const int DefaultPort = 8787;

        // The port can stay busy for a moment after a reload. Give up soon, so an Editor with
        // another project never grabs the port while the first one is reloading.
        const double BindRetrySeconds = 10;
        static double _bindRetryUntil;
        static double _nextBindTry;

        static TcpListener _listener;
        static CancellationTokenSource _cts;
        static Thread _acceptThread;
        static readonly ConcurrentQueue<PendingRequest> _queue = new ConcurrentQueue<PendingRequest>();
        static readonly List<ClientConn> _clients = new List<ClientConn>();
        static readonly object _clientsGate = new object();

        public static int Port { get; private set; } = DefaultPort;
        public static bool IsListening { get; private set; }
        public static int ClientCount
        {
            get { lock (_clientsGate) return _clients.Count; }
        }
        public static string LastRunId { get; set; } = "";
        public static string LastError { get; private set; } = "";

        struct PendingRequest
        {
            public ClientConn Client;
            public BridgeRequest Request;
        }

        class ClientConn
        {
            public TcpClient Tcp;
            public NetworkStream Stream;
            public readonly object WriteGate = new object();
        }

        static HarnessBridge()
        {
            // Unity's background import processes load editor scripts too. One of them taking
            // the port would swallow requests, because it never runs the editor update loop.
            if (AssetDatabase.IsAssetImportWorkerProcess()) return;

            ConsoleBuffer.EnsureSubscribed();
            EditorApplication.update -= Pump;
            EditorApplication.update += Pump;
            EditorApplication.quitting -= Shutdown;
            EditorApplication.quitting += Shutdown;
            // Close sockets cleanly so clients notice the reload at once and the port is free after it.
            AssemblyReloadEvents.beforeAssemblyReload -= Shutdown;
            AssemblyReloadEvents.beforeAssemblyReload += Shutdown;
            HarnessRefresh.Initialize();
            HarnessScenarioJob.Initialize();
            _bindRetryUntil = EditorApplication.timeSinceStartup + BindRetrySeconds;
            Start();
        }

        public static void Start()
        {
            if (IsListening) return;

            // EditorPrefs are shared by every project, so the variable set for this Editor wins.
            Port = EditorPrefs.GetInt("IndieAI.Harness.Port", DefaultPort);
            var env = Environment.GetEnvironmentVariable("UNITY_HARNESS_PORT");
            if (!string.IsNullOrEmpty(env) && int.TryParse(env, out var p) && p > 0)
                Port = p;

            try
            {
                _cts = new CancellationTokenSource();
                _listener = new TcpListener(IPAddress.Loopback, Port);
                // On Windows this option lets several processes listen on one port at once.
                if (Application.platform != RuntimePlatform.WindowsEditor)
                    _listener.Server.SetSocketOption(SocketOptionLevel.Socket, SocketOptionName.ReuseAddress, true);
                KeepFromChildProcesses(_listener.Server);
                _listener.Start();
                IsListening = true;
                LastError = "";

                _acceptThread = new Thread(AcceptLoop) { IsBackground = true, Name = "AIHarness.Accept" };
                _acceptThread.Start();
                Debug.Log($"[AIHarness] Listening on 127.0.0.1:{Port}");
            }
            catch (Exception ex)
            {
                IsListening = false;
                LastError = ex.Message;
                _nextBindTry = EditorApplication.timeSinceStartup + 0.5;
                if (_nextBindTry > _bindRetryUntil)
                    Debug.LogWarning($"[AIHarness] Failed to bind port {Port}: {ex.Message} Is another Unity Editor using it?");
            }
        }

        /// <summary>
        /// Windows hands open sockets to programs started from Unity, such as the code editor.
        /// They would keep the port busy after a domain reload, until they are closed.
        /// </summary>
        static void KeepFromChildProcesses(Socket socket)
        {
#if UNITY_EDITOR_WIN
            const uint HandleFlagInherit = 1;
            SetHandleInformation(socket.Handle, HandleFlagInherit, 0);
#endif
        }

#if UNITY_EDITOR_WIN
        [System.Runtime.InteropServices.DllImport("kernel32.dll", SetLastError = true)]
        static extern bool SetHandleInformation(IntPtr handle, uint mask, uint flags);
#endif

        public static void Shutdown()
        {
            try { _cts?.Cancel(); } catch { /* ignore */ }
            try { _listener?.Stop(); } catch { /* ignore */ }
            IsListening = false;

            lock (_clientsGate)
            {
                foreach (var c in _clients)
                {
                    try { c.Tcp?.Close(); } catch { /* ignore */ }
                }
                _clients.Clear();
            }
        }

        public static void Restart()
        {
            Shutdown();
            Start();
        }

        static void AcceptLoop()
        {
            var token = _cts.Token;
            while (!token.IsCancellationRequested)
            {
                try
                {
                    var tcp = _listener.AcceptTcpClient();
                    tcp.NoDelay = true;
                    KeepFromChildProcesses(tcp.Client);
                    var conn = new ClientConn { Tcp = tcp, Stream = tcp.GetStream() };
                    lock (_clientsGate) _clients.Add(conn);
                    Task.Run(() => ReadLoop(conn, token), token);
                }
                catch (SocketException)
                {
                    if (token.IsCancellationRequested) break;
                }
                catch (ObjectDisposedException)
                {
                    break;
                }
                catch (Exception ex)
                {
                    if (!token.IsCancellationRequested)
                        Debug.LogWarning($"[AIHarness] Accept error: {ex.Message}");
                }
            }
        }

        static void ReadLoop(ClientConn conn, CancellationToken token)
        {
            var stream = conn.Stream;
            var lenBuf = new byte[4];

            try
            {
                while (!token.IsCancellationRequested && conn.Tcp.Connected)
                {
                    if (!ReadExact(stream, lenBuf, 4, token)) break;
                    if (BitConverter.IsLittleEndian) Array.Reverse(lenBuf);
                    int len = BitConverter.ToInt32(lenBuf, 0);
                    if (len <= 0 || len > 16 * 1024 * 1024) break;

                    var body = new byte[len];
                    if (!ReadExact(stream, body, len, token)) break;

                    var json = Encoding.UTF8.GetString(body);
                    BridgeRequest req;
                    try
                    {
                        req = JsonUtility.FromJson<BridgeRequest>(json);
                    }
                    catch (Exception ex)
                    {
                        WriteResponse(conn, new BridgeResponse
                        {
                            id = "",
                            ok = false,
                            error = "Invalid JSON: " + ex.Message,
                            resultJson = "{}"
                        });
                        continue;
                    }

                    if (req == null || string.IsNullOrEmpty(req.method))
                    {
                        WriteResponse(conn, new BridgeResponse
                        {
                            id = req?.id ?? "",
                            ok = false,
                            error = "Missing method",
                            resultJson = "{}"
                        });
                        continue;
                    }

                    _queue.Enqueue(new PendingRequest { Client = conn, Request = req });
                }
            }
            catch (Exception)
            {
                // client disconnected
            }
            finally
            {
                lock (_clientsGate) _clients.Remove(conn);
                try { conn.Tcp.Close(); } catch { /* ignore */ }
            }
        }

        static bool ReadExact(NetworkStream stream, byte[] buffer, int count, CancellationToken token)
        {
            int offset = 0;
            while (offset < count)
            {
                if (token.IsCancellationRequested) return false;
                int n;
                try
                {
                    n = stream.Read(buffer, offset, count - offset);
                }
                catch
                {
                    return false;
                }
                if (n <= 0) return false;
                offset += n;
            }
            return true;
        }

        static void WriteResponse(ClientConn conn, BridgeResponse response)
        {
            try
            {
                var json = JsonUtility.ToJson(response);
                var body = Encoding.UTF8.GetBytes(json);
                var header = BitConverter.GetBytes(body.Length);
                if (BitConverter.IsLittleEndian) Array.Reverse(header);

                lock (conn.WriteGate)
                {
                    conn.Stream.Write(header, 0, 4);
                    conn.Stream.Write(body, 0, body.Length);
                    conn.Stream.Flush();
                }
            }
            catch
            {
                // drop
            }
        }

        static void Pump()
        {
            if (!IsListening && _nextBindTry > 0 && _nextBindTry <= _bindRetryUntil
                && EditorApplication.timeSinceStartup >= _nextBindTry)
                Start();

            // Drain a bounded number of requests per editor tick
            int budget = 8;
            while (budget-- > 0 && _queue.TryDequeue(out var pending))
            {
                BridgeResponse response;
                try
                {
                    var client = pending.Client;
                    response = HarnessHandlers.Dispatch(pending.Request, deferred =>
                    {
                        WriteResponse(client, deferred);
                    });
                }
                catch (Exception ex)
                {
                    response = new BridgeResponse
                    {
                        id = pending.Request.id,
                        ok = false,
                        error = ex.Message,
                        resultJson = "{}"
                    };
                }

                // null => handler will complete asynchronously via the deferred callback
                if (response != null)
                    WriteResponse(pending.Client, response);
            }

            HarnessRefresh.Tick();
            HarnessScenarioJob.Tick();
        }
    }
}
