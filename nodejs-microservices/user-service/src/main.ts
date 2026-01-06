import { NestFactory } from '@nestjs/core';
import { SwaggerModule, DocumentBuilder } from '@nestjs/swagger';
import { AppModule } from './app.module';
import { ValidationPipe } from '@nestjs/common';
import { ErrorSimulationInterceptor } from './interceptors/error-simulation.interceptor';

async function bootstrap() {
  const app = await NestFactory.create(AppModule);
  app.useGlobalPipes(new ValidationPipe());
  
  // Register error simulation interceptor (controlled by SIMULATE_ERROR_RATE env var)
  app.useGlobalInterceptors(new ErrorSimulationInterceptor());

  const config = new DocumentBuilder()
    .setTitle('User Service')
    .setVersion('1.0')
    .build();

  const document = SwaggerModule.createDocument(app, config);
  SwaggerModule.setup('docs', app, document);
  const port = Number(process.env.PORT) || 3000;
  await app.listen(port, '0.0.0.0');
  console.log(`🚀 User service running on port ${port}`);
}
bootstrap();
