// SPDX-License-Identifier: GPL-3.0-or-later

using System.Diagnostics;
using System.Text;
using System.Text.Json;

namespace Meltype.Learning;

// The key event never waits for the local model. Only exact cached requests
// may affect that text; a late result cannot overwrite newer input.
internal interface IOriginalImeSemanticCache
{
    float[]? TryGet(string text);
    void Learn(string text, Action<float[]> save);
}

internal sealed class OriginalImeSemanticWorker : IOriginalImeSemanticCache, IDisposable
{
    internal const int Dimensions = 384;
    private readonly string executable;
    private readonly object gate = new();
    private readonly Queue<Job> teaching = new();
    private readonly Dictionary<string, float[]> cache = new(StringComparer.Ordinal);
    private readonly CancellationTokenSource stop = new();
    private Job? pending;
    private bool running, disposed;
    private string? processing;
    private Process? process;
    private DateTime retryAfter;
    internal event Action? ResultReady;
    private sealed record Job(string Text, Action<float[]>? Save);

    private OriginalImeSemanticWorker(string executable) => this.executable = executable;
    internal static OriginalImeSemanticWorker? FindNear(string helper)
    {
        string? parent = Path.GetDirectoryName(Path.GetFullPath(helper));
        string name = OperatingSystem.IsWindows() ? "node.exe" : "node";
        // Shipped alongside the native helper. No PATH or downloadable plugins.
        var candidate = parent is null ? "" : Path.Combine(parent, "e5", name);
        return File.Exists(candidate) && File.Exists(Path.Combine(Path.GetDirectoryName(candidate)!, "worker.mjs")) && (File.GetAttributes(candidate) & FileAttributes.ReparsePoint) == 0
            ? new(candidate) : null;
    }

    public float[]? TryGet(string text)
    {
        lock (gate)
        {
            if (disposed || DateTime.UtcNow < retryAfter) return null;
            if (cache.TryGetValue(text, out var found)) return found;
            if (processing != text)
            {
                pending = new(text, null);
                Start();
            }
            return null;
        }
    }
    public void Learn(string text, Action<float[]> save)
    {
        lock (gate)
        {
            if (disposed || DateTime.UtcNow < retryAfter) return;
            if (teaching.Count >= 8) teaching.Dequeue();
            teaching.Enqueue(new(text, save));
            Start();
        }
    }

    private void Start()
    {
        if (running) return;
        running = true;
        _ = Task.Run(Drain);
    }

    private async Task Drain()
    {
        while (true)
        {
            Job? job;
            float[]? vector;
            lock (gate)
            {
                if (disposed) { running = false; return; }
                job = teaching.Count > 0 ? teaching.Dequeue() : pending;
                if (job is null) { running = false; return; }
                if (ReferenceEquals(job, pending)) pending = null;
                processing = job.Text;
                cache.TryGetValue(job.Text, out vector);
            }
            try
            {
                vector ??= await Run(job.Text);
                lock (gate)
                {
                    if (disposed) { running = false; return; }
                    if (cache.Count >= 16) cache.Remove(cache.Keys.First());
                    cache[job.Text] = vector;
                }
                if (job.Save is { } save) save(vector);
                else
                {
                    bool newest;
                    lock (gate) newest = !disposed && pending is null;
                    if (newest) ResultReady?.Invoke();
                }
            }
            catch (Exception)
            {
                lock (gate)
                {
                    CloseProcess();
                    retryAfter = DateTime.UtcNow.AddSeconds(30);
                    pending = null;
                    processing = null;
                    teaching.Clear();
                    running = false;
                }
                return;
            }
            finally
            {
                lock (gate) if (processing == job.Text) processing = null;
            }
        }
    }

    private async Task<float[]> Run(string text)
    {
        Process child;
        lock (gate)
        {
            if (disposed) throw new OperationCanceledException();
            if (process is null)
            {
                var info = new ProcessStartInfo(executable)
                {
                    UseShellExecute = false, CreateNoWindow = true,
                    WorkingDirectory = Path.GetDirectoryName(executable)!,
                    RedirectStandardInput = true, RedirectStandardOutput = true,
                    RedirectStandardError = true,
                    StandardInputEncoding = new UTF8Encoding(false),
                    StandardOutputEncoding = new UTF8Encoding(false),
                };
                info.ArgumentList.Add("worker.mjs");
                info.Environment.Remove("NODE_OPTIONS");
                info.Environment.Remove("NODE_PATH");
                info.Environment.Remove("HTTP_PROXY");
                info.Environment.Remove("HTTPS_PROXY");
                info.Environment["HF_HUB_OFFLINE"] = "1";
                process = Process.Start(info) ?? throw new IOException();
                process.ErrorDataReceived += static (_, _) => { };
                process.BeginErrorReadLine();
            }
            child = process;
        }

        using var timeout = CancellationTokenSource.CreateLinkedTokenSource(stop.Token);
        timeout.CancelAfter(TimeSpan.FromSeconds(12));
        using var request = new MemoryStream();
        using (var writer = new Utf8JsonWriter(request))
        {
            writer.WriteStartObject();
            writer.WriteString("id", "1");
            writer.WriteStartArray("texts");
            writer.WriteStringValue(text);
            writer.WriteEndArray();
            writer.WriteEndObject();
        }
        await child.StandardInput.WriteLineAsync(Encoding.UTF8.GetString(request.ToArray()).AsMemory(), timeout.Token);
        await child.StandardInput.FlushAsync(timeout.Token);
        string? line = await child.StandardOutput.ReadLineAsync(timeout.Token);
        if (line is null || line.Length > 32768) throw new InvalidDataException();
        using var response = JsonDocument.Parse(line);
        var root = response.RootElement;
        if (root.GetProperty("id").GetString() != "1") throw new InvalidDataException();
        var matrix = root.GetProperty("vectors");
        if (matrix.GetArrayLength() != 1 || matrix[0].GetArrayLength() != Dimensions) throw new InvalidDataException();
        var values = matrix[0].EnumerateArray().Select(x => x.GetSingle()).ToArray();
        float norm = values.Sum(x => x * x);
        if (!float.IsFinite(norm) || norm < .98f || norm > 1.02f) throw new InvalidDataException();
        return values;
    }

    private void CloseProcess()
    {
        if (process is not { } child) return;
        process = null;
        try { if (!child.HasExited) child.Kill(); } catch (Exception) { }
        child.Dispose();
    }
    public void Dispose()
    {
        lock (gate)
        {
            if (disposed) return;
            disposed = true;
            pending = null;
            teaching.Clear();
            cache.Clear();
            stop.Cancel();
            CloseProcess();
        }
    }
}
