# Use official Playwright image for Node.js on Jammy (Ubuntu 22.04)
# Playwright version MUST match the version in package.json to ensure browser binaries exist.
FROM mcr.microsoft.com/playwright:v1.60.0-jammy

# Set working directory
WORKDIR /app

# Copy package files
COPY package*.json ./

# Install production dependencies
RUN npm install --production

# Copy application source
COPY . .

# Create logs directory
RUN mkdir -p logs

# Port 8080 is the default for Cloud Run
ENV PORT=8080
EXPOSE 8080

# Environment variables for Cloud Run safety
ENV NODE_ENV=production
ENV LOG_LEVEL=info

# Use dumb-init if possible to reap zombie procs, but simple node is usually fine in Cloud Run Gen2
CMD ["node", "server.js"]
