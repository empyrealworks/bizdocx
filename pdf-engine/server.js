/**
 * Empyreal Works — Universal PDF Engine
 * Unified, high-fidelity PDF generation service powered by Playwright.
 * Serves BizDocx, RmWatermarks, ResumeEngine, and future Empyreal apps.
 */

require('dotenv').config();
const express = require('express');
const cors = require('cors');
const helmet = require('helmet');
const rateLimit = require('express-rate-limit');
const { chromium } = require('playwright');
const winston = require('winston');
const WebSocket = require('ws');
const fs = require('fs');
const path = require('path');

// ─── Logger ───────────────────────────────────────────────────────────────────
const logFilePath = process.env.LOG_FILE_PATH || 'logs/pdf-engine.log';
const logDir = path.dirname(logFilePath);

// Auto-create log directory if it doesn't exist
if (!fs.existsSync(logDir)) {
  fs.mkdirSync(logDir, { recursive: true });
}

const consoleFormat = winston.format.combine(
  winston.format.timestamp({ format: 'YYYY-MM-DD HH:mm:ss' }),
  winston.format.colorize(),
  winston.format.printf(({ timestamp, level, message, ...meta }) => {
    const metaStr = Object.keys(meta).length ? ' ' + JSON.stringify(meta) : '';
    return `[${timestamp}] ${level}: ${message}${metaStr}`;
  })
);

const fileFormat = winston.format.combine(
  winston.format.timestamp(),
  winston.format.json()
);

const logger = winston.createLogger({
  level: process.env.LOG_LEVEL || 'info',
  transports: [
    new winston.transports.Console({
      format: consoleFormat
    }),
    new winston.transports.File({
      filename: logFilePath,
      format: fileFormat,
      maxsize: 10 * 1024 * 1024, // 10MB limit per file
      maxFiles: 5 // Keep up to 5 rotated files
    })
  ]
});

// ─── Concurrency Queue ────────────────────────────────────────────────────────
class PromiseQueue {
  constructor(maxConcurrency) {
    this.max = maxConcurrency;
    this.running = 0;
    this.queue = [];
  }

  async run(fn) {
    return new Promise((resolve, reject) => {
      this.queue.push(async () => {
        try {
          const res = await fn();
          resolve(res);
        } catch (err) {
          reject(err);
        }
      });
      this.next();
    });
  }

  next() {
    while (this.running < this.max && this.queue.length > 0) {
      const task = this.queue.shift();
      this.running++;
      task().finally(() => {
        this.running--;
        this.next();
      });
    }
  }
}

const maxConcurrentPdfs = parseInt(process.env.MAX_CONCURRENT_PDFS || '4', 10);
const pdfQueue = new PromiseQueue(maxConcurrentPdfs);

// ─── App Setup ────────────────────────────────────────────────────────────────
const app = express();
const PORT = process.env.PORT || 3001;
const API_KEY = process.env.API_KEY;

app.use(helmet({ contentSecurityPolicy: false }));

app.set('trust proxy', 1);

// CORS: allow specific origins or fall back to env config
const allowedOrigins = process.env.ALLOWED_ORIGINS
  ? process.env.ALLOWED_ORIGINS.split(',').map(o => o.trim())
  : '*';
app.use(cors({ origin: allowedOrigins }));

app.use(express.json({ limit: '50mb' }));
app.use(express.urlencoded({ extended: true, limit: '50mb' }));

// Request logging
app.use((req, res, next) => {
  if (req.path !== '/health') {
    logger.debug(`${req.method} ${req.path}`, { ip: req.ip });
  }
  next();
});

// ─── API Key Auth Middleware ───────────────────────────────────────────────────
function requireApiKey(req, res, next) {
  if (!API_KEY) return next(); // Auth disabled if no API_KEY set

  const provided =
    req.headers['x-api-key'] ||
    req.headers['authorization']?.replace(/^Bearer\s+/i, '');

  if (!provided || provided !== API_KEY) {
    logger.warn('Unauthorized request — bad or missing API key', { ip: req.ip });
    return res.status(401).json({ error: 'Unauthorized. Provide a valid X-Api-Key header.' });
  }
  next();
}

// ─── Rate Limiting ────────────────────────────────────────────────────────────
const limiter = rateLimit({
  windowMs: 15 * 60 * 1000,
  max: parseInt(process.env.RATE_LIMIT_MAX || '200', 10),
  standardHeaders: true,
  legacyHeaders: false,
  message: { error: 'Too many requests. Please try again later.' },
});
app.use('/generate-pdf', limiter);

// ─── Page Format Definitions ──────────────────────────────────────────────────
const PAPER_FORMATS = {
  a4:        { format: 'A4' },
  a3:        { format: 'A3' },
  a5:        { format: 'A5' },
  letter:    { format: 'Letter' },
  legal:     { format: 'Legal' },
  executive: { format: 'Executive' },
  tabloid:   { format: 'Tabloid' },
};

// ─── Browser Pool (singleton with auto-relaunch) ──────────────────────────────
let browserInstance = null;

async function getBrowser() {
  if (!browserInstance || !browserInstance.isConnected()) {
    logger.info('Launching Playwright Chromium browser...');
    browserInstance = await chromium.launch({
      headless: true,
      args: [
        '--no-sandbox',
        '--disable-setuid-sandbox',
        '--disable-dev-shm-usage',
        '--disable-accelerated-2d-canvas',
        '--disable-gpu',
        '--font-render-hinting=none',
        '--disable-extensions',
        '--disable-background-networking',
        '--disable-background-timer-throttling',
        '--disable-backgrounding-occluded-windows',
        '--disable-breakpad',
        '--disable-client-side-phishing-detection',
        '--disable-default-apps',
        '--disable-ipc-flooding-protection',
        '--disable-popup-blocking',
        '--disable-prompt-on-repost',
        '--disable-renderer-backgrounding',
        '--disable-sync',
        '--metrics-recording-only',
        '--no-first-run',
        '--no-default-browser-check',
        '--mute-audio',
      ],
    });
    browserInstance.on('disconnected', () => {
      logger.warn('Browser disconnected — will relaunch on next request.');
      browserInstance = null;
    });
    logger.info('Browser launched successfully.');
  }
  return browserInstance;
}

// ─── Core PDF Generator ───────────────────────────────────────────────────────
async function generatePdf({
  htmlContent,
  paperSize = 'a4',
  orientation = 'portrait',
  margins = {},
  deviceScaleFactor = 2,
  disableJS = false,
}) {
  const normalizedSize = paperSize.toLowerCase();
  const isContinuous = normalizedSize === 'continuous';
  const isLandscape = orientation === 'landscape';

  const browser = await getBrowser();
  const context = await browser.newContext({
    viewport: { width: 794, height: 1123 },
    deviceScaleFactor,
    javaScriptEnabled: !disableJS,
  });
  const page = await context.newPage();

  // Intercept requests to block tracking scripts, ads, and redundant media
  await page.route('**/*', (route) => {
    const req = route.request();
    const type = req.resourceType();
    const url = req.url();

    // Block non-essential media/websocket resources
    if (['media', 'websocket', 'manifest', 'other'].includes(type)) {
      return route.abort('blockedbyclient');
    }

    // Block tracking/analytics domains
    if (/google-analytics|doubleclick|analytics|pixel|facebook/i.test(url)) {
      return route.abort('blockedbyclient');
    }

    route.continue();
  });

  try {
    // Determine CSS @page size string
    let pageSizeCSS = '210mm 297mm'; // A4 default
    if (!isContinuous) {
      const sizeMap = {
        a3: '297mm 420mm', a4: '210mm 297mm', a5: '148mm 210mm',
        letter: '8.5in 11in', legal: '8.5in 14in',
        executive: '7.25in 10.5in', tabloid: '11in 17in',
      };
      pageSizeCSS = sizeMap[normalizedSize] || '210mm 297mm';
      if (isLandscape) pageSizeCSS = pageSizeCSS.split(' ').reverse().join(' ');
    }

    const defaultMargins = { top: '0', right: '0', bottom: '0', left: '0' };
    const resolvedMargins = { ...defaultMargins, ...margins };

    const wrappedHtml = `<!DOCTYPE html>
<html lang="en">
<head>
  <meta charset="UTF-8" />
  <meta name="viewport" content="width=794px, initial-scale=1.0" />
  <style>
    * { -webkit-print-color-adjust: exact !important; print-color-adjust: exact !important; }
    ${!isContinuous ? `@page { size: ${pageSizeCSS}; margin: 0; }` : ''}
    html, body { margin: 0; padding: 0; width: 794px; }
  </style>
</head>
<body>${htmlContent}</body>
</html>`;

    // Wait until 'load' event since we manually resolve font & image states below
    await page.setContent(wrappedHtml, { waitUntil: 'load', timeout: 15_000 });
    await page.waitForFunction(() => document.fonts.ready, { timeout: 10_000 });

    // Wait for all images to finish loading
    await page.evaluate(() => {
      const imgs = Array.from(document.images);
      return Promise.all(
        imgs.map(img =>
          img.complete
            ? Promise.resolve()
            : new Promise(r => { img.onload = r; img.onerror = r; })
        )
      );
    });

    const pdfOptions = {
      printBackground: true,
      margin: resolvedMargins,
      preferCSSPageSize: true,
    };

    if (isContinuous) {
      const contentHeight = await page.evaluate(() => {
        const b = document.body, h = document.documentElement;
        return Math.max(b.scrollHeight, b.offsetHeight, h.clientHeight, h.scrollHeight, h.offsetHeight);
      });
      pdfOptions.width = '794px';
      pdfOptions.height = `${contentHeight + 40}px`;
    } else {
      const formatEntry = PAPER_FORMATS[normalizedSize];
      if (formatEntry) {
        pdfOptions.format = formatEntry.format;
        if (isLandscape) pdfOptions.landscape = true;
      } else {
        pdfOptions.format = 'A4';
      }
    }

    const pdfBuffer = await page.pdf(pdfOptions);
    return pdfBuffer;

  } finally {
    await page.close();
    await context.close();
  }
}

// ─── Routes ───────────────────────────────────────────────────────────────────

// Health check — public, no auth
app.get('/health', (req, res) => {
  res.json({
    status: 'ok',
    service: 'Empyreal PDF Engine',
    version: '2.0.0',
    timestamp: new Date().toISOString(),
    browserReady: !!(browserInstance?.isConnected()),
    authEnabled: !!API_KEY,
  });
});

// Root info — public
app.get('/', (req, res) => {
  res.json({
    service: 'Empyreal Works — Universal PDF Engine',
    version: '2.0.0',
    docs: 'See /health for status. POST /generate-pdf to generate a PDF.',
    supportedFormats: ['a4', 'a3', 'a5', 'letter', 'legal', 'executive', 'tabloid', 'continuous'],
    supportedOrientations: ['portrait', 'landscape'],
  });
});

// Main PDF generation endpoint
app.post('/generate-pdf', requireApiKey, async (req, res) => {
  const startTime = Date.now();
  const memBefore = process.memoryUsage().heapUsed;

  // Support both { html } (BizDocx legacy) and { htmlContent } (ResumeEngine style)
  const htmlContent = req.body.htmlContent || req.body.html;
  const {
    paperSize    = req.body.pageSize || 'a4',  // accept both paperSize and pageSize
    orientation  = 'portrait',
    margins,
    filename     = 'document.pdf',
    deviceScaleFactor,
    disableJS    = req.body.disableJS || false,
  } = req.body;

  // Mask API Key for security logging
  const providedKey = req.headers['x-api-key'] || req.headers['authorization']?.replace(/^Bearer\s+/i, '');
  const apiKeyMask = providedKey ? `***${providedKey.slice(-4)}` : 'none';

  logger.info('PDF generation request received', { 
    filename, 
    paperSize, 
    orientation, 
    disableJS, 
    htmlLength: htmlContent ? htmlContent.length : 0,
    clientIp: req.ip,
    apiKeyMask
  });

  // ── Validation ──
  if (!htmlContent || typeof htmlContent !== 'string') {
    logger.warn('Validation failed — missing or invalid htmlContent', { clientIp: req.ip });
    return res.status(400).json({
      error: 'Missing required field: htmlContent (or html) must be a non-empty string.',
    });
  }
  if (htmlContent.length > 10_000_000) {
    logger.warn('Validation failed — htmlContent exceeds 10MB', { clientIp: req.ip, length: htmlContent.length });
    return res.status(400).json({ error: 'htmlContent exceeds the 10MB limit.' });
  }

  const validSizes = [...Object.keys(PAPER_FORMATS), 'continuous'];
  if (!validSizes.includes(paperSize.toLowerCase())) {
    logger.warn('Validation failed — invalid paperSize', { clientIp: req.ip, paperSize });
    return res.status(400).json({
      error: `Invalid paperSize. Accepted values: ${validSizes.join(', ')}.`,
    });
  }

  if (!['portrait', 'landscape'].includes(orientation)) {
    logger.warn('Validation failed — invalid orientation', { clientIp: req.ip, orientation });
    return res.status(400).json({
      error: 'Invalid orientation. Must be "portrait" or "landscape".',
    });
  }

  try {
    const renderStartTime = Date.now();

    // Use concurrency-controlled queue to schedule PDF render
    const pdfBuffer = await pdfQueue.run(() => generatePdf({
      htmlContent,
      paperSize,
      orientation,
      margins,
      deviceScaleFactor,
      disableJS,
    }));

    const renderElapsed = Date.now() - renderStartTime;
    const totalElapsed = Date.now() - startTime;
    const memAfter = process.memoryUsage().heapUsed;

    logger.info('PDF generated successfully', {
      filename,
      paperSize,
      orientation,
      disableJS,
      htmlLengthChars: htmlContent.length,
      pdfSizeBytes: pdfBuffer.length,
      pdfSizeFormatted: `${(pdfBuffer.length / 1024).toFixed(2)} KB`,
      clientIp: req.ip,
      apiKeyMask,
      queueDepth: pdfQueue.queue.length,
      activeRenders: pdfQueue.running,
      heapMemoryChangeBytes: memAfter - memBefore,
      heapMemoryUsedFormatted: `${(memAfter / 1024 / 1024).toFixed(2)} MB`,
      renderMs: renderElapsed,
      totalRouteMs: totalElapsed,
    });

    res.set({
      'Content-Type':        'application/pdf',
      'Content-Disposition': `attachment; filename="${filename}"`,
      'Content-Length':      pdfBuffer.length,
      'X-Generation-Ms':     renderElapsed,
    });
    return res.send(pdfBuffer);

  } catch (err) {
    const totalElapsed = Date.now() - startTime;
    logger.error('PDF generation failed', { 
      error: err.message, 
      filename, 
      paperSize,
      clientIp: req.ip,
      totalRouteMs: totalElapsed 
    });
    return res.status(500).json({
      error: 'PDF generation failed.',
      ...(process.env.NODE_ENV === 'development' && { details: err.message }),
    });
  }
});

// HTML preview (development only)
app.post('/preview', requireApiKey, (req, res) => {
  if (process.env.NODE_ENV !== 'development') {
    return res.status(403).json({ error: 'Preview endpoint is only available in development mode.' });
  }
  const html = req.body.htmlContent || req.body.html;
  if (!html) return res.status(400).json({ error: 'htmlContent is required.' });
  res.set('Content-Type', 'text/html');
  res.send(html);
});

// ─── 404 & Error Handlers ─────────────────────────────────────────────────────
app.use((req, res) => res.status(404).json({ error: `Route not found: ${req.method} ${req.path}` }));
app.use((err, req, res, _next) => {
  logger.error('Unhandled error', { error: err.message });
  res.status(500).json({ error: 'Internal server error.' });
});

// ─── Graceful Shutdown ────────────────────────────────────────────────────────
async function shutdown(signal) {
  logger.info(`${signal} received — shutting down gracefully...`);
  if (browserInstance) await browserInstance.close().catch(() => {});
  process.exit(0);
}
process.on('SIGTERM', () => shutdown('SIGTERM'));
process.on('SIGINT',  () => shutdown('SIGINT'));

// ─── Start ────────────────────────────────────────────────────────────────────
const server = app.listen(PORT, '0.0.0.0', async () => {
  try {
    await getBrowser();
    logger.info(`✅  Empyreal PDF Engine running on http://0.0.0.0:${PORT}`);
    if (API_KEY) {
      logger.info('🔒  API key authentication is ENABLED');
    } else {
      logger.warn('⚠️   API key authentication is DISABLED (set API_KEY in .env to enable)');
    }
  } catch (err) {
    logger.error('Failed to pre-warm browser on startup', { error: err.message });
  }
});

// ─── Live Audio Interview Proxy (WebSocket) ───────────────────────────────────
const wss = new WebSocket.Server({ noServer: true });

server.on('upgrade', (request, socket, head) => {
  const url = new URL(request.url, `http://${request.headers.host}`);
  
  // Isolate WebSocket traffic exclusively for the live interview
  if (url.pathname === '/api/live-interview') {
    wss.handleUpgrade(request, socket, head, (ws) => {
      wss.emit('connection', ws, request);
    });
  } else {
    socket.destroy();
  }
});

wss.on('connection', (clientWs, req) => {
  logger.info('📱 Flutter App connected to Live Interview Proxy');

  // --- ADD THIS AUTH CHECK ---
  const providedKey = req.headers['x-api-key'] || req.headers['authorization']?.replace(/^Bearer\s+/i, '');
  if (process.env.API_KEY && providedKey !== process.env.API_KEY) {
    logger.warn('Unauthorized WebSocket connection attempt', { ip: req.socket.remoteAddress });
    return clientWs.close(1008, 'Unauthorized'); // 1008 is the standard WS code for Policy Violation
  }
  const openaiApiKey = process.env.OPENAI_API_KEY;
  if (!openaiApiKey) {
    logger.error('OPENAI_API_KEY missing in .env');
    return clientWs.close(1011, 'Server config error');
  }

  // The model is chosen here, not by the app, so a client can't switch to a
  // pricier one. Default is the mini realtime model.
  const model = process.env.OPENAI_REALTIME_MODEL || 'gpt-realtime-2.1-mini';
  const upstream = new WebSocket(`wss://api.openai.com/v1/realtime?model=${encodeURIComponent(model)}`, {
    headers: { Authorization: `Bearer ${openaiApiKey}` },
  });

  let isUpstreamOpen = false;
  const messageQueue = [];

  // Drop any model override the client tries to send in session.update.
  const sanitize = (raw) => {
    const text = raw.toString();
    if (!text.includes('"session.update"')) return text;
    try {
      const msg = JSON.parse(text);
      if (msg.type === 'session.update' && msg.session) delete msg.session.model;
      return JSON.stringify(msg);
    } catch {
      return text;
    }
  };

  upstream.on('open', () => {
    logger.info('🧠 Connected to OpenAI Realtime API', { model });
    isUpstreamOpen = true;
    while (messageQueue.length > 0) upstream.send(messageQueue.shift());
  });

  // Route: App -> OpenAI
  clientWs.on('message', (message) => {
    const text = sanitize(message);
    if (isUpstreamOpen) upstream.send(text);
    else messageQueue.push(text);
  });

  // Route: OpenAI -> App
  upstream.on('message', (data) => {
    if (clientWs.readyState === WebSocket.OPEN) clientWs.send(data.toString());
  });

  // Teardown
  clientWs.on('close', () => {
    logger.info('📱 Flutter App disconnected');
    if (upstream.readyState === WebSocket.OPEN || upstream.readyState === WebSocket.CONNECTING) upstream.close();
  });

  upstream.on('close', (code, reason) => {
    logger.info('🧠 OpenAI Realtime connection closed', { code, reason: reason?.toString() });
    if (clientWs.readyState === WebSocket.OPEN) clientWs.close();
  });

  // Error Handling
  clientWs.on('error', (err) => logger.error('Client WS Error', { error: err.message }));
  upstream.on('error', (err) => logger.error('OpenAI WS Error', { error: err.message }));
});

module.exports = app;