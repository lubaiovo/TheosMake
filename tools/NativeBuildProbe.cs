// Development benchmark only; this is not the TheosMake build engine.
// Runs the same Windows Clang directly or through one Bash process per source.
using System;
using System.Collections.Generic;
using System.Diagnostics;
using System.Globalization;
using System.IO;
using System.Linq;
using System.Text;
using System.Threading.Tasks;
using System.Web.Script.Serialization;

internal static class NativeBuildProbe
{
    static string Quote(string value)
    {
        // Windows command-line quoting, including trailing backslashes.
        var result = new StringBuilder("\"");
        int slashes = 0;
        foreach (char ch in value)
        {
            if (ch == '\\') { slashes++; continue; }
            if (ch == '"') result.Append('\\', slashes * 2 + 1);
            else result.Append('\\', slashes);
            result.Append(ch);
            slashes = 0;
        }
        result.Append('\\', slashes * 2);
        return result.Append('"').ToString();
    }

    static string Run(string executable, IEnumerable<string> arguments)
    {
        var start = new ProcessStartInfo(executable, string.Join(" ", arguments.Select(Quote)))
        {
            UseShellExecute = false,
            RedirectStandardOutput = true,
            RedirectStandardError = true,
            CreateNoWindow = true
        };
        using (var process = Process.Start(start))
        {
            var stdout = process.StandardOutput.ReadToEndAsync();
            var stderr = process.StandardError.ReadToEndAsync();
            process.WaitForExit();
            Task.WaitAll(stdout, stderr);
            if (process.ExitCode != 0)
                throw new Exception(executable + " exited " + process.ExitCode + ":\n" + stderr.Result + stdout.Result);
            return stdout.Result + stderr.Result;
        }
    }

    static Dictionary<string, object> Inspect(string path)
    {
        using (var reader = new BinaryReader(File.OpenRead(path)))
        {
            if (reader.ReadUInt32() != 0xfeedfacf) throw new Exception("Expected little-endian 64-bit Mach-O: " + path);
            uint cpu = reader.ReadUInt32();
            uint subtype = reader.ReadUInt32();
            uint kind = reader.ReadUInt32();
            uint commands = reader.ReadUInt32();
            reader.ReadUInt32();
            uint flags = reader.ReadUInt32();
            reader.ReadUInt32();
            var loads = new List<string>();
            for (uint i = 0; i < commands; i++)
            {
                long offset = reader.BaseStream.Position;
                uint command = reader.ReadUInt32();
                uint size = reader.ReadUInt32();
                if (size < 8 || offset + size > reader.BaseStream.Length) throw new Exception("Invalid Mach-O load command");
                loads.Add("0x" + command.ToString("x"));
                reader.BaseStream.Position = offset + size;
            }
            if (cpu != 0x0100000c) throw new Exception("Expected arm64 Mach-O");
            return new Dictionary<string, object> {
                { "path", Path.GetFullPath(path) }, { "cpu", "arm64" }, { "cpuSubtype", subtype },
                { "fileType", kind }, { "flags", flags }, { "loadCommands", loads },
                { "bytes", reader.BaseStream.Length }
            };
        }
    }

    static Dictionary<string, object> Measure(string compiler, string bash, string wrapper,
        string directory, int units, int jobs, string mode, int repeat)
    {
        var watch = Stopwatch.StartNew();
        Parallel.For(0, units, new ParallelOptions { MaxDegreeOfParallelism = jobs }, unit =>
        {
            var arguments = new List<string> {
                "-target", "arm64-apple-ios14.0", "-O2", "-c",
                Path.Combine(directory, "unit" + unit + ".c"),
                "-o", Path.Combine(directory, mode + "-" + jobs + "-" + repeat + "-" + unit + ".o")
            };
            if (mode == "bash")
                Run(bash, new[] { "--noprofile", "--norc", wrapper, compiler }.Concat(arguments));
            else Run(compiler, arguments);
        });
        watch.Stop();
        return new Dictionary<string, object> {
            { "mode", mode }, { "jobs", jobs }, { "repeat", repeat },
            { "wallSeconds", Math.Round(watch.Elapsed.TotalSeconds, 4) }, { "units", units }
        };
    }

    public static int Main(string[] args)
    {
        try
        {
            if (args.Length < 6) throw new Exception("Usage: probe.exe CLANG OUTPUT JOBS UNITS REPEATS BASH_OR_DASH");
            string compiler = Path.GetFullPath(args[0]);
            string directory = Path.GetFullPath(args[1]);
            int jobs = int.Parse(args[2], CultureInfo.InvariantCulture);
            int units = int.Parse(args[3], CultureInfo.InvariantCulture);
            int repeats = int.Parse(args[4], CultureInfo.InvariantCulture);
            string bash = args[5] == "-" ? null : Path.GetFullPath(args[5]);
            if (!File.Exists(compiler) || (bash != null && !File.Exists(bash))) throw new Exception("Compiler or Bash does not exist");
            if (jobs < 1 || jobs > 256 || units < 2 || units > 512 || repeats < 1 || repeats > 10)
                throw new Exception("Invalid job, unit or repeat count");
            Directory.CreateDirectory(directory);
            for (int unit = 0; unit < units; unit++)
            {
                var code = new StringBuilder();
                for (int function = 0; function < 96; function++)
                    code.AppendFormat(CultureInfo.InvariantCulture,
                        "unsigned unit{0}_f{1}(unsigned x) {{ for (unsigned i=0; i<128; ++i) x=(x*1664525u+1013904223u)^(x>>(i&15)); return x; }}\n", unit, function);
                File.WriteAllText(Path.Combine(directory, "unit" + unit + ".c"), code.ToString(), new UTF8Encoding(false));
            }
            string wrapper = Path.Combine(directory, "exec-compiler.sh");
            File.WriteAllText(wrapper, "#!/usr/bin/env bash\nset -e\ncompiler=$1\nshift\nexec \"$compiler\" \"$@\"\n", new UTF8Encoding(false));
            string version = Run(compiler, new[] { "--version" }).Trim();
            // Warm Clang and the file cache. This benchmark does not claim cold-cache results.
            Run(compiler, new[] { "-target", "arm64-apple-ios14.0", "-O2", "-c", Path.Combine(directory, "unit0.c"), "-o", Path.Combine(directory, "warmup.o") });
            var measurements = new List<Dictionary<string, object>>();
            var modes = bash == null ? new[] { "direct" } : new[] { "direct", "bash" };
            var jobCounts = jobs == 1 ? new[] { 1 } : new[] { 1, jobs };
            for (int repeat = 0; repeat < repeats; repeat++)
            {
                // Alternate order to reduce systematic warm-cache and thermal bias.
                var order = from mode in modes from count in jobCounts select new { mode, count };
                foreach (var item in repeat % 2 == 0 ? order : order.Reverse())
                {
                    var sample = Measure(compiler, bash, wrapper, directory, units, item.count, item.mode, repeat);
                    measurements.Add(sample);
                    Console.WriteLine("{0}, jobs={1}, repeat={2}: {3}s", item.mode, item.count, repeat, sample["wallSeconds"]);
                }
            }
            var report = new Dictionary<string, object> {
                { "recordedUtc", DateTime.UtcNow.ToString("o") }, { "os", Environment.OSVersion.ToString() },
                { "logicalProcessorsVisible", Environment.ProcessorCount }, { "compiler", version },
                { "compilerPath", compiler }, { "bashPath", bash },
                { "target", "arm64-apple-ios14.0" }, { "optimization", "O2" },
                { "functionsPerUnit", 96 }, { "measurements", measurements },
                { "sampleObject", Inspect(Path.Combine(directory, "warmup.o")) },
                { "scope", "Synthetic compiler process benchmark; no SDK, Theos rules, Logos, signing, packaging, or device test. Bash mode adds one minimal exec shell per source; this is not a complete MSYS versus Win32 product comparison." }
            };
            File.WriteAllText(Path.Combine(directory, "results.json"), new JavaScriptSerializer().Serialize(report), new UTF8Encoding(false));
            return 0;
        }
        catch (Exception error)
        {
            Console.Error.WriteLine(error.GetBaseException().Message);
            return 1;
        }
    }
}
