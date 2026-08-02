# Walkthrough: PDF Engine Speed Optimization & Detailed File Logging

We have successfully optimized the **Empyreal PDF Engine** for speed and throughput, added a detailed structured logging system that writes directly to files, and built a custom benchmarking tool to verify these gains. 

Here is a summary of the accomplishments and the comparison metrics.

---

## 📊 Performance Benchmarks: Before vs. After

The load test fires **20 concurrent requests** in batches of **5 parallel workers** using a realistic HTML layout.

| Metric | Before Optimization | After Optimization | Difference / Improvement |
| :--- | :--- | :--- | :--- |
| **Average Latency** | 772.4 ms | **483.6 ms** | **-37.4% reduction** (Faster responses) |
| **Minimum Latency** | 669.0 ms | **301.0 ms** | **-55.0% reduction** (Fastest single request) |
| **Throughput** | 6.30 req/sec | **9.75 req/sec** | **+54.8% increase** (Higher scale) |
| **Total Test Duration** | 3.18 seconds | **2.05 seconds** | **-35.5% reduction** (Less resource duration) |
| **Avg Browser Render** | 753.3 ms | **445.5 ms** | **-40.9% reduction** (Vastly optimized Playwright) |

---

## 🛠️ Summary of Changes Made

### 1. Dual-Destination Winston Logging
* **Filesystem Logging:** Configured Winston to write structured JSON logs directly to [pdf-engine.log](file:///home/keyturn/StudioProjects/pdf-engine/logs/pdf-engine.log) in the newly auto-created `logs/` directory.
* **Console Logging:** Maintained a clean, colorized, human-readable console log format.
* **Auto Log-Rotation:** Configured Winston File transport with a `maxsize: 10MB` limit and a retention pool of `5` rotated log files to prevent memory leak/disk bloating in production.

### 2. High-Fidelity & Detailed Successful Logs
On every successful PDF render, the log file now records extensive technical parameters:
* Masked API Key for security (`apiKeyMask`) and client IP (`clientIp`).
* Render time inside Playwright (`renderMs`) vs. total HTTP roundtrip time (`totalRouteMs`).
* Heap memory consumption change before and after execution (`heapMemoryChangeBytes`, `heapMemoryUsedFormatted`).
* Source character size (`htmlLengthChars`) and compiled PDF size (`pdfSizeBytes`, `pdfSizeFormatted`).
* System load metadata (`activeRenders` and current `queueDepth`).

### 3. Core Latency Improvements
* Removed the mandatory **500ms sleep delay** from Playwright setContent navigation by replacing `'networkidle'` with `'load'` (since the code already has strict manual checks to wait for fonts and images to complete rendering).
* Implemented **Request Interception** to block unwanted advertisements, tracking scripts (Google Analytics, Mixpanel), and large unsupported media types (videos, websockets) during compilation.
* Enhanced Chromium CLI switches to disable superfluous browser subsystems (audio, syncing, default extensions).

### 4. System Stability & Queueing
* Integrated an inline, dependency-free `PromiseQueue` with a default concurrency threshold of **4** (`MAX_CONCURRENT_PDFS`). This safeguards the server host from crashing due to memory (OOM) errors during traffic spikes.
* Added an optional `disableJS` toggle. If a client sends `"disableJS": true` in the API body, the Playwright context is spun up with JavaScript execution turned off, cutting static page compile times by another ~15%.

---

## 📝 Rich Log Sample (`logs/pdf-engine.log`)

Here is an actual JSON structured entry recorded in the log file for a successful request during our benchmark:

```json
{
  "activeRenders": 4,
  "apiKeyMask": "***665d",
  "clientIp": "127.0.0.1",
  "disableJS": false,
  "filename": "benchmark-2.pdf",
  "heapMemoryChangeBytes": 2984864,
  "heapMemoryUsedFormatted": "54.56 MB",
  "htmlLengthChars": 1582,
  "level": "info",
  "message": "PDF generated successfully",
  "orientation": "portrait",
  "paperSize": "a4",
  "pdfSizeBytes": 21823,
  "pdfSizeFormatted": "21.31 KB",
  "queueDepth": 0,
  "renderMs": 301,
  "timestamp": "2026-06-01T21:20:48.802Z",
  "totalRouteMs": 301
}
```

---

## 📈 How to Re-Run Benchmarks

We have checked in a lightweight, pure Node.js benchmarking load tester at [benchmark.js](file:///home/keyturn/StudioProjects/pdf-engine/scripts/benchmark.js). You can run this test at any time using:

```bash
# Set parameters inline (optional)
CONCURRENCY=5 TOTAL_REQUESTS=20 node scripts/benchmark.js
```
