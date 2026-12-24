#!/usr/bin/env python3
"""Compile production transfer code against an isolated local Range server."""
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from pathlib import Path
from tempfile import TemporaryDirectory
from threading import Thread, Lock
import re, subprocess, time

block = 4 * 1024 * 1024
content = bytes(range(251)) * 52000
starts = []
interrupted = []
active = peak = 0
lock = Lock()

class Server(BaseHTTPRequestHandler):
    def log_message(self, *args):
        pass

    def reply(self, start=0, end=len(content)-1, partial=False):
        self.send_response(206 if partial else 200)
        self.send_header("Content-Length", str(end - start + 1))
        self.send_header("ETag", '"revision1"')
        self.send_header("Accept-Ranges", "bytes")
        if partial:
            self.send_header("Content-Range", f"bytes {start}-{end}/{len(content)}")
        self.end_headers()

    def do_HEAD(self):
        self.reply()

    def do_GET(self):
        global active, peak
        if self.path == '/ignored' or not self.headers.get('Range'):
            self.reply()
            try:
                self.wfile.write(content)
            except OSError:
                pass
            return
        assert self.headers.get("If-Match") == '"revision1"'
        start, end = map(int,re.fullmatch(r'bytes=(\d+)-(\d+)',self.headers["Range"]).groups())
        if self.path == '/flaky':
            with lock:
                interrupted.append(start)
                fail = start == block and interrupted.count(start) == 1
            if start == block * 2: time.sleep(0.1)
            self.reply(start,end,True)
            if fail:
                self.wfile.write(content[start:start+8192])
                self.close_connection = True
            else:
                self.wfile.write(content[start:end+1])
            return
        with lock:
            active += 1
            peak = max(active, peak)
            starts.append(start)
        try:
            time.sleep(0.09)
            self.reply(start, end, True)
            self.wfile.write(content[start:end+1])
        finally:
            with lock:
                active -= 1

swift = r'''
import Foundation
struct NetworkUsagePolicy: Sendable {
    static let shared = Self()
    static let allowsDownloads = false
    func requireDownloadAllowed() throws {}
}
@main struct Checks {
    static func main() async throws {
        let dir = URL(fileURLWithPath: CommandLine.arguments[1])
        let base = URL(string: CommandLine.arguments[2])!
        let file = dir.appendingPathComponent("transfer.resume")
        let dest = dir.appendingPathComponent("movie")
        var job = DownloadJob()
        precondition(job.sample(100, 1000, now: 100))
        precondition(job.sample(200, 1000, now: 101) && job.rate == 100 && job.fraction == 0.2)
        precondition(!job.sample(201, 1000, now: 101.01))
        let encoded = try JSONEncoder().encode(job)
        let decoded = try JSONDecoder().decode(DownloadJob.self,from:encoded)
        precondition(decoded.bytes == 200)
        let lost = URLError(.networkConnectionLost)
        precondition(job.retryDelay(for: lost, limit: 0) == nil)
        precondition(job.retryDelay(for: lost, limit: 2) == 0)
        precondition(job.retryDelay(for: lost, limit: 2) == 1)
        job.bytes = 100
        precondition(job.retryDelay(for: lost, limit: 2) == nil)
        job.bytes = 300
        precondition(job.retryDelay(for: lost, limit: 2) == 0)
        precondition(job.retryDelay(for: URLError(.cancelled), limit: 2) == nil)
        job.restart()
        precondition(job.phase == .waiting && job.attempts == 0)
        let request = URLRequest(url: base.appendingPathComponent("movie"))
        do {
            _ = try await Task {
                try await RangeDownload.copy(request, file: file, destination: dest) { bytes, _ in
                    if bytes > 0 { withUnsafeCurrentTask { $0?.cancel() } }
                }
            }.value
            fatalError("cancellation ignored")
        } catch is CancellationError {} catch URLError.cancelled {}
        let resumed = try await RangeDownload.copy(request, file: file, destination: dest) { _,_ in }
        precondition(resumed)
        let flaky = URLRequest(url: base.appendingPathComponent("flaky"))
        let recovered = dir.appendingPathComponent("recovered")
        do {
            let result = try await RangeDownload.copy(flaky, file: file, destination: recovered) { _,_ in }
            precondition(result)
        } catch {
            precondition(job.retryDelay(for: error, limit: 3) == 0)
            let result = try await RangeDownload.copy(flaky, file: file, destination: recovered) { _,_ in }
            precondition(result)
        }
        let ignored = URLRequest(url: base.appendingPathComponent("ignored"))
        let fallback = try await RangeDownload.copy(ignored, file: file, destination: dest) { _,_ in }
        precondition(!fallback)
        try await HTTPDownloader().download(ignored, to: dir.appendingPathComponent("single"), resumeURL: file) { _,_ in }
    }
}
'''
root = Path(__file__).resolve().parents[1] / 'Sources/LucentApp'
with TemporaryDirectory() as d, ThreadingHTTPServer(('127.0.0.1',0),Server) as http:
    Thread(target=http.serve_forever,daemon=True).start()
    p = Path(d)
    (p/'test.swift').write_text(swift)
    subprocess.run(['xcrun','swiftc','-parse-as-library','-swift-version','6',str(root/'DownloadTransfer.swift'),str(root/'HTTPDownloader.swift'),str(p/'test.swift'),'-o',str(p/'check')],check=True)
    subprocess.run([str(p/'check'),d,f'http://127.0.0.1:{http.server_port}'],check=True,timeout=30)
    http.shutdown()
    assert (p/'movie').read_bytes()==content==(p/'single').read_bytes()
    assert (p/'recovered').read_bytes()==content
    assert interrupted.count(0)==1 and interrupted.count(block)==2,interrupted
    assert interrupted.count(block * 2)==1,interrupted
    assert starts.count(0)==1 and peak>=2,(starts,peak)
    print('PASS: network interruption, retry budget, progress, cancellation, checkpoint reuse, parallel ranges, single fallback, byte equality')
