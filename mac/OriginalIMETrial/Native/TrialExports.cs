// SPDX-License-Identifier: GPL-3.0-or-later
using System.Runtime.InteropServices;
using Meltype.Config;
using Meltype.Dictionary;
using Meltype.Engine;
using Meltype.Ime;

public static class TrialExports
{
    private static OriginalImeNativeRuntime? runtime;

    [UnmanagedCallersOnly(EntryPoint = "originalime_init")]
    public static int Init(IntPtr helper, IntPtr profile, IntPtr model)
    {
        if (runtime is not null) return 1;
        try
        {
            var modelPath = Marshal.PtrToStringUTF8(model);
            Environment.SetEnvironmentVariable("ORIGINALIME_SPACE_MODEL",
                !string.IsNullOrEmpty(modelPath) && File.Exists(modelPath) ? modelPath : null);
            Meltype.Diagnostics.Log.Suppress = true;
            Meltype.Diagnostics.Log.RecordText = false;
            runtime = new OriginalImeNativeRuntime(Marshal.PtrToStringUTF8(helper)!,
                Marshal.PtrToStringUTF8(profile)!, correctionTrial: true, includeSeimeSeed: true, lateResults: false);
            return 1;
        }
        catch { return 0; }
    }

    [UnmanagedCallersOnly(EntryPoint = "originalime_create")]
    public static IntPtr Create()
    {
        try { return runtime is null ? IntPtr.Zero :
            GCHandle.ToIntPtr(GCHandle.Alloc(runtime.CreateHost(new ScopeEnvironment(runtime.Snippets)))); }
        catch { return IntPtr.Zero; }
    }

    [UnmanagedCallersOnly(EntryPoint = "originalime_handle")]
    public static IntPtr Handle(IntPtr handle, IntPtr data)
    {
        try
        {
            if (handle == IntPtr.Zero || Marshal.PtrToStringUTF8(data) is not { Length: < 65536 } json ||
                GCHandle.FromIntPtr(handle).Target is not ImeHost host || ImeHost.Parse(json) is not { } request ||
                request.ImeOpen != true || request.Field is not { } field ||
                field.Before is not null || field.After is not null || field.Selection is not null ||
                field.Traits?.Any(trait => trait != ImeTrait.Private) == true ||
                request is not (ImeEvent.KeyPressed or ImeEvent.CommitRequested or ImeEvent.CandidateClicked or ImeEvent.CandidateHighlighted))
                return IntPtr.Zero;
            return Marshal.StringToCoTaskMemUTF8(host.Handle(request).ToJson());
        }
        catch { return IntPtr.Zero; }
    }

    [UnmanagedCallersOnly(EntryPoint = "originalime_destroy")]
    public static void Destroy(IntPtr handle)
    {
        if (handle == IntPtr.Zero) return;
        try { GCHandle.FromIntPtr(handle).Free(); } catch { }
    }

    [UnmanagedCallersOnly(EntryPoint = "originalime_free")]
    public static void Free(IntPtr value) => Marshal.FreeCoTaskMem(value);

    [UnmanagedCallersOnly(EntryPoint = "originalime_shutdown")]
    public static void Shutdown()
    {
        try { runtime?.Dispose(); } catch { }
        runtime = null;
    }

    private sealed class ScopeEnvironment(SnippetStore snippets) : IImeEnvironment
    {
        public InputMode? InputMethod => null;
        public SnippetStore Snippets => snippets;
        public string? ClipboardText => null;
        public string? OtherTipVersion => null;
    }
}
