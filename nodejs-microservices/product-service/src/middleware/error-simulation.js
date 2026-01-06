// Error simulation middleware
// Controlled by SIMULATE_ERROR_RATE environment variable (0.0 - 1.0)
// Default: 0 (no errors)

const SIMULATE_ERROR_RATE = parseFloat(process.env.PRODUCT_SERVICE_ERROR_RATE || '0');

const errorSimulationMiddleware = (req, res, next) => {
  if (SIMULATE_ERROR_RATE > 0 && Math.random() < SIMULATE_ERROR_RATE) {
    return res.status(500).json({
      statusCode: 500,
      message: 'Simulated error for testing purposes',
      error: 'Internal Server Error',
    });
  }
  next();
};

module.exports = { errorSimulationMiddleware, SIMULATE_ERROR_RATE };
