// SPDX-License-Identifier: GPL-3.0-or-later

using System.Security.Cryptography;
using System.Text;
using System.Text.Json;
using System.Text.Json.Serialization;

namespace Meltype.Learning;

/// <summary>Opt-in correction preferences keyed only by salted digests. Not encryption or anonymization.</summary>
internal sealed partial class OriginalImeCorrections
{
    private const int MaxRows = 128, MaxBytes = 262144, MaxWeight = 3;
    private const string Format = "OriginalIME.corrections.v1";
    private static readonly int[] SketchLengths = [2, 4, 8];
    private static readonly CorrectionJsonContext Json = new(new JsonSerializerOptions { UnmappedMemberHandling = JsonUnmappedMemberHandling.Disallow, MaxDepth = 6 });
    private readonly object gate = new();
    private readonly string? path;
    private readonly IOriginalImeSemanticCache? semantic;
    private byte[] salt = RandomNumberGenerator.GetBytes(32);
    private List<Entry> entries = [];
    private byte[]? persistedFingerprint;
    private bool unavailable;
    private volatile bool enabled = true;
    private volatile int count;
    private string? lastError;

    internal sealed record Entry(string Reading, string Rejected, string Chosen, string?[] Left, string?[] Right, int Weight)
    {
        // Only a recorded override of an actual learning-promoted choice carries this marker.
        [JsonIgnore(Condition = JsonIgnoreCondition.WhenWritingNull)]
        public string? RankedFrom { get; init; }
        [JsonIgnore(Condition = JsonIgnoreCondition.WhenWritingNull)]
        public byte[]? E5V1 { get; init; }
    }
    internal sealed record Store(string Format, string Salt, List<Entry> Entries, [property: JsonRequired] bool Enabled);

    [JsonSerializable(typeof(Store))]
    private partial class CorrectionJsonContext : JsonSerializerContext;

    internal OriginalImeCorrections(string? path, IOriginalImeSemanticCache? semantic = null)
    {
        this.path = path;
        this.semantic = semantic;
        if (path is null) return;
        try
        {
            var bytes = ReadExisting(path);
            if (bytes is null) return;
            var store = JsonSerializer.Deserialize(bytes, Json.Store);
            if (store is null || store.Format != Format || !IsHex(store.Salt, 64) ||
                store.Entries is null || store.Entries.Count > MaxRows || store.Entries.Any(e =>
                    e is null || !IsHex(e.Reading, 32) || !IsHex(e.Rejected, 32) || !IsHex(e.Chosen, 32) ||
                    e.Rejected == e.Chosen || (e.RankedFrom is not null &&
                        (!IsHex(e.RankedFrom, 32) || e.RankedFrom == e.Rejected)) ||
                    !ValidSketch(e.Left) || !ValidSketch(e.Right) ||
                    (e.Left.All(x => x is null) && e.Right.All(x => x is null)) ||
                    e.Weight is < 1 or > MaxWeight) ||
                store.Entries.GroupBy(e => (e.Reading, e.Rejected, e.Chosen, e.RankedFrom, L: string.Join(':', e.Left), R: string.Join(':', e.Right))).Any(g => g.Count() > 1))
                throw new InvalidDataException();
            salt = Convert.FromHexString(store.Salt);
            entries = store.Entries; count = entries.Count; enabled = store.Enabled;
            persistedFingerprint = SHA256.HashData(bytes);
        }
        catch (Exception e) when (IsStoreError(e))
        {
            unavailable = true; enabled = false;
            lastError = "Correction learning data could not be read safely.";
        }
    }

    internal bool Enabled
    {
        get => enabled;
        set
        {
            lock (gate)
            {
                if (!unavailable && enabled != value)
                    Save(entries, salt, value);
            }
        }
    }
    internal int Count => count;
    internal string? LastError { get { lock (gate) return lastError; } }

    internal bool Teach(string reading, string rejected, string chosen, string left, string right, string? rankedFrom = null, string? context = null)
    {
        lock (gate)
        {
            if (!enabled || unavailable || !Usable(reading) || !Usable(rejected) || !Usable(chosen) || rejected == chosen ||
                (rankedFrom is not null && (!Usable(rankedFrom) || rankedFrom == rejected)))
                return false;
            var l = Sketch(left, false);
            var r = Sketch(right, true);
            if (l.All(x => x is null) && r.All(x => x is null)) return false;
            var item = new Entry(Digest("reading", reading), Digest("candidate", rejected), Digest("candidate", chosen), l, r, 1)
            {
                RankedFrom = rankedFrom is null ? null : Digest("candidate", rankedFrom),
            };
            var next = new List<Entry>(entries);
            // Preserve the exact-reversal behavior for old-style rows. For a
            // confirmed learned override, retain both contexts and record a local veto.
            if (item.RankedFrom is null)
                next.RemoveAll(e => e.RankedFrom is null && e.Reading == item.Reading && e.Rejected == item.Chosen &&
                    e.Chosen == item.Rejected && e.Left.SequenceEqual(l) && e.Right.SequenceEqual(r));
            int index = next.FindIndex(e => e.Reading == item.Reading && e.Rejected == item.Rejected &&
                e.Chosen == item.Chosen && e.RankedFrom == item.RankedFrom &&
                e.Left.SequenceEqual(l) && e.Right.SequenceEqual(r));
            if (index >= 0)
            {
                item = item with { Weight = Math.Min(MaxWeight, next[index].Weight + 1) };
                next.RemoveAt(index);
            }
            next.Add(item); // newest last; oldest observations evicted
            if (next.Count > MaxRows) next.RemoveAt(0);
            bool saved = Save(next, salt, enabled);
            if (saved && context is not null && semantic is not null)
            {
                semantic.Learn(context, vector => AttachSemanticVector(item, vector));
            }
            return saved;
        }
    }

    internal string? Prefer(string reading, string first, IEnumerable<string> candidates, string left, string right, string? context = null)
    {
        // Never pause an ordinary key while a learned embedding is being committed to disk.
        if (!Monitor.TryEnter(gate)) return null;
        try
        {
            if (!enabled || unavailable || entries.Count == 0 || !Usable(reading) || !Usable(first)) return null;
            var readingKey = Digest("reading", reading);
            var rejectedKey = Digest("candidate", first);
            if (!entries.Exists(e => e.Reading == readingKey &&
                (e.RankedFrom ?? e.Rejected) == rejectedKey)) return null;
            var maps = new Dictionary<string, string>(StringComparer.Ordinal) { [rejectedKey] = first };
            foreach (var c in candidates)
                if (Usable(c) && c != first)
                    maps.TryAdd(Digest("candidate", c), c);
            if (maps.Count <= 1) return null;

            var scores = new Dictionary<string, List<(int Context, int Weight, int Order)>>(StringComparer.Ordinal);
            var vetoes = new Dictionary<string, (int Context, int Order)>(StringComparer.Ordinal);
            var l = Sketch(left, false);
            var r = Sketch(right, true);
            bool counterCorrectionInExactContext = false;
            string? latestExactChoice = null;

            for (int i = 0; i < entries.Count; i++)
            {
                var e = entries[i];
                if (e.Reading != readingKey) continue;
                var reversal = e.RankedFrom == rejectedKey;
                if ((e.RankedFrom ?? e.Rejected) != rejectedKey) continue;
                var rs = SharedPrefixLength(e.Right, r);
                var ls = SharedPrefixLength(e.Left, l);
                // Contradictory right context remains a veto for positive matches.
                if (e.Right[0] is not null && r[0] is not null && rs == 0) continue;
                if (rs < 2 && ls < 4) continue;
                var score = rs * 3 + ls;
                if (reversal)
                {
                    // A counter-correction stays local: even a match on the right
                    // cannot override an explicitly different known left context.
                    if (e.Left[0] is not null && l[0] is not null && ls == 0) continue;
                    var veto = (Context: score, Order: i);
                    if (!vetoes.TryGetValue(e.Rejected, out var old) || veto.CompareTo(old) > 0)
                        vetoes[e.Rejected] = veto;
                }
                if (e.Left.SequenceEqual(l) && e.Right.SequenceEqual(r))
                {
                    counterCorrectionInExactContext |= reversal;
                    latestExactChoice = e.Chosen;
                }
                if (!maps.ContainsKey(e.Chosen)) continue;
                if (!scores.TryGetValue(e.Chosen, out var observations))
                    scores[e.Chosen] = observations = [];
                observations.Add((score, e.Weight, i));
            }

            // When the user has counter-corrected in this exact bounded context,
            // the last explicit choice wins even over older reinforced choices.
            if (counterCorrectionInExactContext && latestExactChoice is not null &&
                maps.TryGetValue(latestExactChoice, out var exact))
                return latestExactChoice == rejectedKey ? null : exact;

            // Suppress only the learned boost, never remove a valid engine candidate.
            // Evaluate individual positive observations so a veto against an old
            // exact match does not erase a later, equally specific explicit choice.
            var ranked = scores.Select(pair =>
                {
                    bool hasVeto = vetoes.TryGetValue(pair.Key, out var veto);
                    var allowed = pair.Value.Where(s => !hasVeto ||
                        s.Context > veto.Context || (s.Context == veto.Context && s.Order > veto.Order));
                    return (Key: pair.Key, Score: allowed.Select(s => (s.Context, s.Weight)).DefaultIfEmpty().Max());
                })
                .Where(pair => pair.Score.Context > 0).OrderByDescending(pair => pair.Score).Take(2).ToArray();
            if (ranked.Length != 0 && (ranked.Length == 1 || ranked[0].Score != ranked[1].Score))
                return ranked[0].Key == rejectedKey ? null : maps[ranked[0].Key];

            // A known lexical veto is never bypassed by a semantic guess.
            // With no strong lexical decision, broaden only among candidates that
            // already exist for this reading and baseline, from explicit corrections.
            if (context is null || semantic is null) return null;
            var eligible = entries.Select((entry, order) => (entry, order))
                .Where(x => x.entry.Reading == readingKey && (x.entry.RankedFrom ?? x.entry.Rejected) == rejectedKey &&
                    x.entry.E5V1 is { Length: OriginalImeSemanticWorker.Dimensions } &&
                    (maps.ContainsKey(x.entry.Chosen) || x.entry.RankedFrom is not null)).ToArray();
            if (eligible.Length == 0 || semantic.TryGet(context) is not { } query) return null;
            return SemanticChoice(eligible, maps, vetoes, query, rejectedKey);
        }
        finally { Monitor.Exit(gate); }
    }

    private static string? SemanticChoice((Entry entry, int order)[] eligible, Dictionary<string, string> maps,
        Dictionary<string, (int Context, int Order)> lexicalVetoes, float[] query, string baseline)
    {
        const double similarityFloor = .90, margin = .025;
        var evidence = eligible.Select(x => (x.entry, x.order, similarity: Similarity(x.entry.E5V1!, query))).ToArray();
        var promotions = evidence
            .Where(x => x.similarity >= similarityFloor && maps.ContainsKey(x.entry.Chosen) &&
                !lexicalVetoes.ContainsKey(x.entry.Chosen) &&
                !evidence.Any(n => n.entry.RankedFrom is not null && n.entry.Rejected == x.entry.Chosen &&
                    n.similarity >= similarityFloor && (n.order > x.order || n.similarity > x.similarity + margin)))
            .GroupBy(x => x.entry.Chosen)
            .Select(g => (key: g.Key, score: g.Max(x => x.similarity)))
            .OrderByDescending(x => x.score).Take(2).ToArray();
        if (promotions.Length == 0 || promotions[0].key == baseline ||
            (promotions.Length == 2 && promotions[0].score - promotions[1].score < margin)) return null;
        return maps[promotions[0].key];
    }

    private static double Similarity(byte[] vector, float[] query)
    {
        double dot = 0, norm = 0;
        for (int i = 0; i < vector.Length; i++)
        {
            int n = vector[i] - 128;
            dot += n * query[i];
            norm += n * n;
        }
        return norm == 0 ? -1 : dot / Math.Sqrt(norm);
    }

    private void AttachSemanticVector(Entry item, float[] vector)
    {
        lock (gate)
        {
            if (!enabled || unavailable) return;
            int index = entries.FindIndex(e => ReferenceEquals(e, item));
            if (index < 0) return;
            float max = vector.Max(v => Math.Abs(v));
            if (max <= 0) return;
            var quantized = vector.Select(v => (byte)(128 + (int)Math.Round(127 * v / max))).ToArray();
            var next = new List<Entry>(entries);
            next[index] = item with { E5V1 = quantized };
            Save(next, salt, enabled);
        }
    }

    internal bool Reset()
    {
        lock (gate)
        {
            // Do not delete or replace an unrecognized file, even on reset.
            if (unavailable) return false;
            return Save([], RandomNumberGenerator.GetBytes(32), enabled);
        }
    }

    private bool Save(List<Entry> next, byte[] nextSalt, bool nextEnabled)
    {
        string? temp = null;
        try
        {
            if (path is not null)
            {
                var full = Path.GetFullPath(path);
                var existing = ReadExisting(full);
                var fingerprint = existing is null ? null : SHA256.HashData(existing);
                if ((persistedFingerprint is null) != (fingerprint is null) ||
                    (persistedFingerprint is not null && !persistedFingerprint.SequenceEqual(fingerprint!)))
                    throw new InvalidDataException();
                var bytes = JsonSerializer.SerializeToUtf8Bytes(new Store(Format, Convert.ToHexString(nextSalt), next, nextEnabled), Json.Store);
                if (bytes.Length > MaxBytes) throw new InvalidDataException();
                Directory.CreateDirectory(Path.GetDirectoryName(full)!);
                var tempPath = full + "." + Guid.NewGuid().ToString("N") + ".tmp";
                using (var stream = new FileStream(tempPath, FileMode.CreateNew, FileAccess.Write, FileShare.None))
                {
                    temp = tempPath;
                    stream.Write(bytes);
                    stream.Flush(flushToDisk: true);
                }
                File.Move(temp, full, overwrite: fingerprint is not null);
                temp = null;
                persistedFingerprint = SHA256.HashData(bytes);
            }
            entries = next; count = next.Count;
            salt = nextSalt; enabled = nextEnabled;
            lastError = null;
            return true;
        }
        catch (Exception e) when (IsStoreError(e))
        {
            enabled = false; lastError = "Correction learning data could not be written safely.";
            return false;
        }
        finally
        {
            if (temp is not null)
                try { File.Delete(temp); } catch (Exception e) when (IsStoreError(e)) { }
        }
    }

    private static byte[]? ReadExisting(string path)
    {
        try
        {
            if ((File.GetAttributes(path) & (FileAttributes.ReparsePoint | FileAttributes.Directory)) != 0)
                throw new InvalidDataException();
            using var stream = new FileStream(path, FileMode.Open, FileAccess.Read, FileShare.Read);
            if (stream.Length is <= 0 or > MaxBytes) throw new InvalidDataException();
            byte[] bytes = new byte[(int)stream.Length];
            stream.ReadExactly(bytes);
            if (stream.ReadByte() != -1) throw new InvalidDataException();
            return bytes;
        }
        catch (FileNotFoundException) { return null; }
        catch (DirectoryNotFoundException) { return null; }
    }

    private string?[] Sketch(string input, bool right)
    {
        // Keep only the near side of the cursor, preserving word boundaries.
        input ??= "";
        if (input.Length > 32) input = right ? input[..32] : input[^32..];
        input = right ? input.TrimStart() : input.TrimEnd();
        var runes = input.EnumerateRunes().ToArray();
        return SketchLengths.Select(n => runes.Length >= n
            ? Digest(right ? "right" : "left", string.Concat((right ? runes.Take(n) : runes.TakeLast(n)).Select(x => x.ToString())))
            : null).ToArray();
    }

    private string Digest(string tag, string value) =>
        Convert.ToHexString(HMACSHA256.HashData(salt, Encoding.UTF8.GetBytes(tag + "\0" + value)).AsSpan(0, 16));

    private static int SharedPrefixLength(string?[] a, string?[] b)
    {
        for (int i = SketchLengths.Length - 1; i >= 0; i--)
            if (a[i] is not null && a[i] == b[i]) return SketchLengths[i];
        return 0;
    }

    private static bool Usable(string? s) => !string.IsNullOrWhiteSpace(s) && s.Length <= 256;
    private static bool IsStoreError(Exception e) => e is IOException or UnauthorizedAccessException or InvalidDataException or ArgumentException or NotSupportedException or JsonException;
    private static bool IsHex(string? s, int length) => s is not null && s.Length == length && s.All(c => char.IsAsciiHexDigitUpper(c));
    private static bool ValidSketch(string?[]? s) => s is { Length: 3 } &&
        s.All(x => x is null || IsHex(x, 32)) &&
        (s[1] is null || s[0] is not null) && (s[2] is null || s[1] is not null);
}
