import express from "express";
import dotenv from "dotenv";
import { startConsumer } from "./src/queue/consumer.js";
import { errorSimulationMiddleware } from "./src/middleware/error-simulation.js";

dotenv.config();
const app = express();

// Error simulation middleware (controlled by SIMULATE_ERROR_RATE env var)
app.use(errorSimulationMiddleware);

app.get("/", (req, res) => {
  res.send("🔔 Notification service running");
});

const port = Number(process.env.PORT) || 3000;

app.listen(port, "0.0.0.0", async () => {
  console.log(`🚀 Notification service running on port ${port}`);
  await startConsumer();
});
