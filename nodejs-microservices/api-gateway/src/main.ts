import { NestFactory } from '@nestjs/core';
import { AppModule } from './app.module';
import { HttpExceptionFilter } from './filters/http-exception.filter';
import { ErrorSimulationInterceptor } from './interceptors/error-simulation.interceptor';

async function bootstrap() {
  const app = await NestFactory.create(AppModule);
  
  // Register the global exception filter
  app.useGlobalFilters(new HttpExceptionFilter());
  
  // Register error simulation interceptor (controlled by SIMULATE_ERROR_RATE env var)
  app.useGlobalInterceptors(new ErrorSimulationInterceptor());
  
  await app.listen(process.env.PORT ?? 3011);
}
bootstrap();
