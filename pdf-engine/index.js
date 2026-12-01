/**
 * ResumeEngine AI — PDF Microservice
 * Express + Playwright high-fidelity PDF generation engine.
 */

require('dotenv').config();
const express = require('express');
const cors = require('cors');
const helmet = require('helmet');
const rateLimit = require('express-rate-limit');
const { chromium } = require('playwright');
const winston = require('winston');

// ─── Logger ──────────────────────────────────────────────────────────────────
const logger = winston.createLogger({
  level: process.env.LOG_LEVEL || 'debug', // Default to debug for more info
  format: winston.format.combine(
    winston.format.timestamp(),
    winston.format.colorize(),
    winston.format.printf(({ timestamp, level, message, ...meta }) => {
      const metaStr = Object.keys(meta).length ? JSON.stringify(meta) : '';
      return `[${timestamp}] ${level}: ${message} ${metaStr}`;
    })
  ),
  transports: [new winston.transports.Console()],
});

// ─── App Setup ────────────────────────────────────────────────────────────────
const app = express();
const PORT = process.env.PORT || 3001;

app.use(helmet({ contentSecurityPolicy: false }));
app.use(cors({ origin: process.env.ALLOWED_ORIGINS?.split(',') || '*' }));
app.use(express.json({ limit: '10mb' }));
app.use(express.urlencoded({ extended: true, limit: '10mb' }));

// Middleware for basic request logging
app.use((req, res, next) => {
  logger.debug(`${req.method} ${req.url} - IP: ${req.ip}`);
  next();
});

const limiter = rateLimit({
  windowMs: 15 * 60 * 1000, // 15 minutes
  max: 100,
  standardHeaders: true,
  legacyHeaders: false,
  message: { error: 'Too many requests, please try again later.' },
});
app.use('/generate-pdf', limiter);

// ─── Page Size Definitions (inches at 96 DPI) ─────────────────────────────────
const PAGE_SIZES = {
  A4:     { width: '8.27in',  height: '11.69in' },
  Letter: { width: '8.5in',  height: '11in'    },
  Legal:  { width: '8.5in',  height: '14in'    },
};

// ─── Browser Pool ─────────────────────────────────────────────────────────────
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
      ],
    });

    browserInstance.on('disconnected', () => {
      logger.warn('Browser disconnected — will relaunch on next request.');
      browserInstance = null;
    });
  }
  return browserInstance;
}

// ─── PDF Generation Core ──────────────────────────────────────────────────────
async function generatePdf({
  htmlContent,
  pageSize = 'A4',
  orientation = 'portrait',
  margins = {},
}) {
  const size = PAGE_SIZES[pageSize] ?? PAGE_SIZES['A4'];
  const isLandscape = orientation === 'landscape';

  const width  = isLandscape ? size.height : size.width;
  const height = isLandscape ? size.width  : size.height;

  const defaultMargins = { top: '0', right: '0', bottom: '0', left: '0' };
  const resolvedMargins = { ...defaultMargins, ...margins };

  logger.debug('Starting generatePdf core logic', { pageSize, orientation });

  const browser = await getBrowser();
  logger.debug('Browser instance acquired');

  const context = await browser.newContext({
    viewport: { width: 794, height: 1123 },
    deviceScaleFactor: 2,
  });
  logger.debug('Browser context created');

  const page = await context.newPage();
  logger.debug('New page created');

  try {
    // Inject base styles that guarantee correct rendering
    const wrappedHtml = `<!DOCTYPE html>
<html lang="en">
<head>
  <meta charset="UTF-8" />
  <meta name="viewport" content="width=794px, initial-scale=1.0" />
  <style>
    * { -webkit-print-color-adjust: exact !important; print-color-adjust: exact !important; }
    @page { size: ${width} ${height}; margin: 0; }
    html, body { margin: 0; padding: 0; width: ${isLandscape ? size.height : size.width}; }
  </style>
</head>
<body>
${htmlContent}
</body>
</html>`;

    logger.debug('Setting page content...', { htmlLength: wrappedHtml.length });
    await page.setContent(wrappedHtml, {
      waitUntil: 'networkidle',
      timeout: 30_000,
    });
    logger.debug('Page content set (networkidle)');

    // Wait for fonts & images
    logger.debug('Waiting for fonts to load...');
    await page.waitForFunction(() => document.fonts.ready, { timeout: 10_000 });
    logger.debug('Fonts ready');

    logger.debug('Checking for images completion...');
    await page.evaluate(() => {
      const imgs = Array.from(document.images);
      return Promise.all(
        imgs.map(img => img.complete
          ? Promise.resolve()
          : new Promise(r => { img.onload = r; img.onerror = r; })
        )
      );
    });
    logger.debug('Images checked/loaded');

    logger.debug('Generating PDF buffer...');
    const pdfBuffer = await page.pdf({
      width,
      height,
      printBackground: true,
      margin: resolvedMargins,
      preferCSSPageSize: true,
    });
    logger.debug('PDF buffer generated successfully', { bufferSize: pdfBuffer.length });

    return pdfBuffer;

  } catch (err) {
    logger.error('Error during generation in Playwright', { error: err.message, stack: err.stack });
    throw err;
  } finally {
    logger.debug('Closing page and context...');
    await page.close();
    await context.close();
  }
}

// ─── Routes ───────────────────────────────────────────────────────────────────

// Health check
app.get('/health', (req, res) => {
  res.json({
    status: 'ok',
    service: 'ResumeEngine PDF Engine',
    version: '1.0.0',
    timestamp: new Date().toISOString(),
    browserReady: !!browserInstance?.isConnected(),
  });
});

// Main PDF generation endpoint
app.post('/generate-pdf', async (req, res) => {
  const startTime = Date.now();
  const {
    htmlContent,
    pageSize    = 'A4',
    orientation = 'portrait',
    margins,
    filename    = 'resume.pdf',
  } = req.body;

  logger.info('Received PDF generation request', { filename, pageSize, orientation });

  // Validation
  if (!htmlContent || typeof htmlContent !== 'string') {
    logger.warn('Validation failed: htmlContent missing or not a string');
    return res.status(400).json({ error: 'htmlContent (string) is required.' });
  }
  if (htmlContent.length > 5_000_000) {
    logger.warn('Validation failed: htmlContent too large', { length: htmlContent.length });
    return res.status(400).json({ error: 'htmlContent exceeds 5MB limit.' });
  }
  if (!['A4', 'Letter', 'Legal'].includes(pageSize)) {
    logger.warn('Validation failed: invalid pageSize', { pageSize });
    return res.status(400).json({ error: 'pageSize must be A4, Letter, or Legal.' });
  }
  if (!['portrait', 'landscape'].includes(orientation)) {
    logger.warn('Validation failed: invalid orientation', { orientation });
    return res.status(400).json({ error: 'orientation must be portrait or landscape.' });
  }

  try {
    const pdfBuffer = await generatePdf({ htmlContent, pageSize, orientation, margins });

    const elapsed = Date.now() - startTime;
    logger.info('PDF request completed successfully', { bytes: pdfBuffer.length, ms: elapsed });

    res.set({
      'Content-Type':        'application/pdf',
      'Content-Disposition': `attachment; filename="${filename}"`,
      'Content-Length':      pdfBuffer.length,
      'X-Generation-Ms':     elapsed,
    });

    return res.send(pdfBuffer);

  } catch (err) {
    logger.error('PDF generation route failed', { error: err.message, stack: err.stack });
    return res.status(500).json({
      error: 'PDF generation failed.',
      details: process.env.NODE_ENV === 'development' ? err.message : undefined,
    });
  }
});

// HTML preview endpoint (returns HTML for debugging)
app.post('/preview', async (req, res) => {
  if (process.env.NODE_ENV !== 'development') {
    return res.status(403).json({ error: 'Preview endpoint is only available in development.' });
  }
  const { htmlContent } = req.body;
  if (!htmlContent) return res.status(400).json({ error: 'htmlContent required.' });
  res.set('Content-Type', 'text/html');
  res.send(htmlContent);
});

// ─── Error Handling ───────────────────────────────────────────────────────────
app.use((req, res) => {
  logger.warn('Route not found', { url: req.url });
  res.status(404).json({ error: 'Route not found.' });
});

app.use((err, req, res, _next) => {
  logger.error('Unhandled express error', { error: err.message, stack: err.stack });
  res.status(500).json({ error: 'Internal server error.' });
});

// ─── Graceful Shutdown ────────────────────────────────────────────────────────
async function shutdown(signal) {
  logger.info(`Received ${signal}, shutting down gracefully...`);
  if (browserInstance) {
    await browserInstance.close().catch(() => {});
  }
  process.exit(0);
}
process.on('SIGTERM', () => shutdown('SIGTERM'));
process.on('SIGINT',  () => shutdown('SIGINT'));

// ─── Start ────────────────────────────────────────────────────────────────────
app.listen(PORT, '0.0.0.0', async () => { // Explicitly listen on all interfaces
  // Pre-warm the browser
  try {
    await getBrowser();
    logger.info(`✅  PDF Engine running on port ${PORT}`);
    logger.info(`Listening on http://0.0.0.0:${PORT}`);
  } catch (err) {
    logger.error('Failed to launch browser on startup', { error: err.message });
  }
});

module.exports = app;