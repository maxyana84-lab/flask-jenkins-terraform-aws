"""Minimal Flask API used to demonstrate the CI/CD pipeline."""
import os

from flask import Flask, jsonify, request


def create_app() -> Flask:
    app = Flask(__name__)

    # Set at build time by the Dockerfile (Jenkins passes the git commit).
    # The /health route returns it, so after a deploy we can prove that
    # the new version is the one actually answering.
    version = os.environ.get("APP_VERSION", "dev")

    @app.get("/")
    def index():
        return "Hello, DevOps!"

    @app.post("/echo")
    def echo():
        payload = request.get_json(silent=True)
        if payload is None:
            return jsonify(error="Request body must be valid JSON"), 400
        return jsonify(payload)

    @app.get("/health")
    def health():
        return jsonify(status="ok", version=version)

    return app


app = create_app()

if __name__ == "__main__":
    app.run(host="0.0.0.0", port=int(os.environ.get("PORT", "8000")))
