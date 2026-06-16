#!/usr/bin/env python3
"""Embedding sidecar — wraps sentence-transformers for the graph server.

Endpoints:
  GET  /health  → {"status": "ok", "model": "...", "dimension": 384, "device": "...", "ready": true}
  POST /embed   → {"texts": ["..."]} → {"embeddings": [[...]]}

Requires: pip install sentence-transformers torch flask
"""
import os
import torch
from flask import Flask, request, jsonify
from sentence_transformers import SentenceTransformer

MODEL_NAME = os.environ.get("EMBED_MODEL", "all-MiniLM-L6-v2")
PORT = int(os.environ.get("EMBED_PORT", "8081"))

device = "mps" if torch.backends.mps.is_available() else "cuda" if torch.cuda.is_available() else "cpu"
model = SentenceTransformer(MODEL_NAME, device=device)
dimension = model.get_sentence_embedding_dimension()

app = Flask(__name__)


@app.route("/health")
def health():
    return jsonify(status="ok", model=MODEL_NAME, dimension=dimension, device=device, ready=True)


@app.route("/embed", methods=["POST"])
def embed():
    data = request.get_json(force=True)
    texts = data.get("texts", [])
    if not texts:
        return jsonify(embeddings=[])
    embeddings = model.encode(texts, normalize_embeddings=True).tolist()
    return jsonify(embeddings=embeddings)


if __name__ == "__main__":
    print(f"Embedding sidecar: model={MODEL_NAME} dim={dimension} device={device} port={PORT}")
    app.run(host="0.0.0.0", port=PORT)
