FROM python:3.11-slim

WORKDIR /app

COPY requirements.txt .

RUN pip install --no-cache-dir -r requirements.txt

COPY app/ ./app/

# Lambda Web Adapter: a Lambda extension that forwards Lambda events to uvicorn
# as plain HTTP. Only Lambda starts extensions, so ECS and Docker ignore it.
# Pinned: the tag is the contract (AWS_LWA_* settings are on the function).
COPY --from=public.ecr.aws/awsguru/aws-lambda-adapter:1.1.0 /lambda-adapter /opt/extensions/lambda-adapter

EXPOSE 8000

CMD ["uvicorn", "app.main:app", "--host", "0.0.0.0", "--port", "8000"]