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
            ConsoleBuffer.EnsureSubscribed();
            EditorApplication.update -= Pump;
            EditorApplication.update += Pump;
            EditorApplication.quitting -= Shutdown;
            EditorApplication.quitting += Shutdown;
            Start();
        }

        public static void Start()
        {
            if (IsListening) return;

            Port = DefaultPort;
            var env = Environment.GetEnvironmentVariable("UNITY_HARNESS_PORT");
            if (!string.IsNullOrEmpty(env) && int.TryParse(env, out var p) && p > 0)
                Port = p;

            // Prefer EditorPrefs override
            Port = EditorPrefs.GetInt("IndieAI.Harness.Port", Port);

            try
            {
                _cts = new CancellationTokenSource();
                _listener = new TcpListener(IPAddress.Loopback, Port);
                _listener.Server.SetSocketOption(SocketOptionLevel.Socket, SocketOptionName.ReuseAddress, true);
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
                Debug.LogWarning($"[AIHarness] Failed to bind port {Port}: {ex.Message}");
            }
        }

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
        }
    }
}
