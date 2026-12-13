using System;
using System.Collections.Generic;
using System.IO;
using System.IO.Compression;
using System.Net;
using System.Net.Sockets;
using System.Text;
using System.Text.RegularExpressions;
using System.Threading;

namespace CompLock
{
    static class Build { public const string Date = "test"; }

    static class DownloadTest
    {
        static readonly byte[] plain = new byte[80000];
        static byte[] data;
        static int requests;
        static void Serve(TcpListener server, string mode)
        {
            try
            {
                while (true)
                using (TcpClient client = server.AcceptTcpClient())
                using (NetworkStream s = client.GetStream())
                {
                    var reader = new StreamReader(s, Encoding.ASCII);
                    string line = reader.ReadLine();
                    bool second = line.Contains("/second");
                    int origin = second ? 50000 : 0;
                    int size = second ? data.Length - origin : 50000;
                    int start = 0, last = size - 1;
                    bool range = false;
                    while (!string.IsNullOrEmpty(line = reader.ReadLine()))
                    {
                        Match m = Regex.Match(line, @"^Range: bytes=(\d+)-(\d*)", RegexOptions.IgnoreCase);
                        if (!m.Success || mode == "ignored") continue;
                        range = true;
                        start = int.Parse(m.Groups[1].Value);
                        if (m.Groups[2].Success && m.Groups[2].Length > 0) last = Math.Min(last, int.Parse(m.Groups[2].Value));
                    }
                    requests++;
                    string status = range ? "206 Partial Content" : "200 OK";
                    int announced = mode == "wrong" ? start + 1 : start;
                    string headers = "HTTP/1.1 " + status + "\r\nConnection: close\r\nContent-Length: " + (last - start + 1) + "\r\n";
                    if (range) headers += "Content-Range: bytes " + announced + "-" + last + "/" + size + "\r\n";
                    byte[] h = Encoding.ASCII.GetBytes(headers + "\r\n");
                    s.Write(h, 0, h.Length);
                    int n = Math.Min(15552, last - start + 1);
                    if (mode == "broken") n = 0;
                    s.Write(data, origin + start, n);
                    if (mode == "stall" && requests == 1) Thread.Sleep(1300);
                }
            }
            catch (SocketException) { }
            catch (ObjectDisposedException) { }
        }

        static void Check(string mode)
        {
            requests = 0;
            var server = new TcpListener(IPAddress.Loopback, 0);
            server.Start();
            Web.Base = "http://127.0.0.1:" + ((IPEndPoint)server.LocalEndpoint).Port;
            var worker = new Thread(() => Serve(server, mode));
            worker.IsBackground = true;
            worker.Start();
            int progress = 0;
            try
            {
                using (var parts = new PartStream(new List<string> { "/first", "/second" }, data.Length, n => progress += n, 1000))
                using (var z = new DeflateStream(parts, CompressionMode.Decompress))
                using (var output = new MemoryStream())
                {
                    z.CopyTo(output);
                    parts.CopyTo(Stream.Null);
                    if (mode != "stall" && mode != "truncated") throw new Exception("Accepted " + mode);
                    if (progress != data.Length || parts.Total != data.Length || output.Length != plain.Length ||
                        Crc32.Of(output.ToArray()) != Crc32.Of(plain)) throw new Exception("Incorrect resumed data or progress");
                }
            }
            catch (InvalidDataException e)
            {
                if ((mode != "ignored" && mode != "wrong") || !e.Message.Contains("resume") || requests != 2) throw;
            }
            catch (IOException e)
            {
                if (mode != "broken" || requests != 4 || !e.Message.Contains("stalled")) throw;
            }
            finally { server.Stop(); worker.Join(3000); }
            Console.WriteLine("  ok    download: " + mode + " (" + requests + " requests)");
        }

        static int Main()
        {
            try
            {
                new Random(42).NextBytes(plain);
                using (var buf = new MemoryStream())
                {
                    using (var z = new DeflateStream(buf, CompressionMode.Compress, true)) z.Write(plain, 0, plain.Length);
                    data = buf.ToArray();
                }
                foreach (string mode in new[] { "stall", "truncated", "ignored", "wrong", "broken" }) Check(mode);
                return 0;
            }
            catch (Exception e) { Console.Error.WriteLine(e); return 1; }
        }
    }
}
