/**
 * Empyreal PDF Engine — Load-Testing & Benchmark Script
 * High-performance, pure Node.js script using built-in fetch.
 * Compares before/after latencies under concurrent load.
 */

const fs = require('fs');
const path = require('path');

// Configuration
const TARGET_URL = process.env.BENCHMARK_URL || 'http://localhost:3001/generate-pdf';
const API_KEY = process.env.API_KEY || '22f1e16912be3002903c657984ea75760e6a7e634ffd10816e699fc6ffe8665d';
const CONCURRENCY = parseInt(process.env.CONCURRENCY || '5', 10);
const TOTAL_REQUESTS = parseInt(process.env.TOTAL_REQUESTS || '20', 10);

const testHtml = `
<!DOCTYPE html>
<html>
<head>
  <meta charset="UTF-8" />
  <title>Invoice & PDF Benchmark Report</title>
  <style>
    body { font-family: sans-serif; color: #333; padding: 40px; }
    h1 { color: #5e9eff; border-bottom: 2px solid #5e9eff; padding-bottom: 10px; }
    p { line-height: 1.6; }
    .card { background: #f8f9fa; border: 1px solid #ddd; padding: 15px; border-radius: 6px; margin: 15px 0; }
  </style>
</head>
<body>
  <h1>Invoice & PDF Benchmark Report</h1>
  <p>This is a standard PDF generation payload designed to test system latency and concurrency performance under load.</p>
  <div class="card">
    <h3>System Metadata</h3>
    <p>Target Server: ${TARGET_URL}</p>
    <p>Timestamp: ${new Date().toISOString()}</p>
  </div>
  <div class="card">
    <h3>Sample Data Table</h3>
    <table style="width: 100%; border-collapse: collapse;">
      <thead>
        <tr style="background: #eee;">
          <th style="padding: 8px; border: 1px solid #ddd; text-align: left;">Item</th>
          <th style="padding: 8px; border: 1px solid #ddd; text-align: center;">Qty</th>
          <th style="padding: 8px; border: 1px solid #ddd; text-align: right;">Price</th>
        </tr>
      </thead>
      <tbody>
        <tr>
          <td style="padding: 8px; border: 1px solid #ddd;">Standard Rendering Task</td>
          <td style="padding: 8px; border: 1px solid #ddd; text-align: center;">1</td>
          <td style="padding: 8px; border: 1px solid #ddd; text-align: right;">$0.00</td>
        </tr>
      </tbody>
    </table>
  </div>
</body>
</html>
`;

async function runBenchmark() {
  console.log('===================================================');
  console.log('🚀  EMPYREAL PDF ENGINE — CONCURRENT BENCHMARK  🚀');
  console.log('===================================================');
  console.log(`Target URL:        ${TARGET_URL}`);
  console.log(`Total Requests:    ${TOTAL_REQUESTS}`);
  console.log(`Concurrency:       ${CONCURRENCY}`);
  console.log(`Payload Size:      ${Buffer.byteLength(testHtml)} bytes`);
  console.log('===================================================\n');

  const latencies = [];
  const renderTimes = [];
  let successfulRequests = 0;
  let failedRequests = 0;
  const errors = [];

  const queue = Array.from({ length: TOTAL_REQUESTS }, (_, i) => i + 1);
  const startTime = Date.now();

  async function worker() {
    while (queue.length > 0) {
      const id = queue.shift();
      const jobStart = Date.now();
      try {
        const response = await fetch(TARGET_URL, {
          method: 'POST',
          headers: {
            'Content-Type': 'application/json',
            'X-Api-Key': API_KEY,
          },
          body: JSON.stringify({
            htmlContent: testHtml,
            paperSize: 'a4',
            filename: `benchmark-${id}.pdf`,
          }),
        });

        const elapsed = Date.now() - jobStart;
        latencies.push(elapsed);

        if (response.status === 200) {
          const buffer = await response.arrayBuffer();
          successfulRequests++;
          const renderMs = parseInt(response.headers.get('x-generation-ms') || '0', 10);
          if (renderMs) renderTimes.push(renderMs);
          console.log(`[Job ${String(id).padStart(2, '0')}] Success in ${elapsed}ms (Engine render: ${renderMs}ms, Size: ${buffer.byteLength} bytes)`);
        } else {
          failedRequests++;
          const text = await response.text();
          errors.push(`HTTP ${response.status}: ${text}`);
          console.log(`[Job ${String(id).padStart(2, '0')}] Failed in ${elapsed}ms (HTTP ${response.status})`);
        }
      } catch (err) {
        const elapsed = Date.now() - jobStart;
        latencies.push(elapsed);
        failedRequests++;
        errors.push(err.message);
        console.log(`[Job ${String(id).padStart(2, '0')}] Error in ${elapsed}ms: ${err.message}`);
      }
    }
  }

  // Spawn parallel workers
  const workers = Array.from({ length: CONCURRENCY }, () => worker());
  await Promise.all(workers);

  const totalTime = Date.now() - startTime;
  const rps = (successfulRequests + failedRequests) / (totalTime / 1000);

  // Compute Latency Stats
  latencies.sort((a, b) => a - b);
  const sum = latencies.reduce((a, b) => a + b, 0);
  const avg = sum / latencies.length || 0;
  const min = latencies[0] || 0;
  const max = latencies[latencies.length - 1] || 0;
  const p95 = latencies[Math.floor(latencies.length * 0.95)] || 0;

  // Compute Engine Render Stats
  renderTimes.sort((a, b) => a - b);
  const renderSum = renderTimes.reduce((a, b) => a + b, 0);
  const renderAvg = renderSum / renderTimes.length || 0;

  console.log('\n===================================================');
  console.log('📊                  BENCHMARK RESULTS              ');
  console.log('===================================================');
  console.log(`Total Duration:      ${(totalTime / 1000).toFixed(2)} seconds`);
  console.log(`Throughput:          ${rps.toFixed(2)} req/sec`);
  console.log(`Success Rate:        ${((successfulRequests / TOTAL_REQUESTS) * 100).toFixed(1)}% (${successfulRequests}/${TOTAL_REQUESTS})`);
  console.log(`Failed/Errored:      ${failedRequests}`);
  console.log('---------------------------------------------------');
  console.log(`Latency - Min:       ${min}ms`);
  console.log(`Latency - Avg:       ${avg.toFixed(1)}ms`);
  console.log(`Latency - p95:       ${p95}ms`);
  console.log(`Latency - Max:       ${max}ms`);
  console.log('---------------------------------------------------');
  console.log(`Engine Render - Avg: ${renderAvg.toFixed(1)}ms (from X-Generation-Ms)`);
  console.log('===================================================');

  if (errors.length > 0) {
    console.log('\nSample Errors encountered:');
    Array.from(new Set(errors)).slice(0, 5).forEach(e => console.log(` - ${e}`));
  }
}

runBenchmark().catch(console.error);
