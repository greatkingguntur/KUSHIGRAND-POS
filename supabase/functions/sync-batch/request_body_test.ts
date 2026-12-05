import { readBoundedJson } from "./request_body.ts";

Deno.test("accepts valid JSON without a Content-Length header", async () => {
  const request = new Request("https://example.test", {
    method: "POST",
    body: JSON.stringify({ operations: [{ id: "one" }] }),
  });
  const result = await readBoundedJson(request, 1024);
  if (!result.ok) throw new Error("Expected valid JSON to be accepted");
  if ((result.value as { operations: unknown[] }).operations.length !== 1) {
    throw new Error("Parsed request body did not match");
  }
});

Deno.test("rejects a streamed body over the limit without Content-Length", async () => {
  const request = new Request("https://example.test", {
    method: "POST",
    body: new ReadableStream<Uint8Array>({
      start(controller) {
        controller.enqueue(new TextEncoder().encode('{"payload":"'));
        controller.enqueue(new Uint8Array(32).fill(120));
        controller.enqueue(new TextEncoder().encode('"}'));
        controller.close();
      },
    }),
    // Deliberately omit Content-Length to exercise chunked/unknown-size bodies.
  });
  const result = await readBoundedJson(request, 16);
  if (result.ok || result.error !== "request_too_large") {
    throw new Error("Expected oversized streamed body to be rejected");
  }
});

Deno.test("rejects malformed JSON", async () => {
  const request = new Request("https://example.test", { method: "POST", body: "{" });
  const result = await readBoundedJson(request, 32);
  if (result.ok || result.error !== "invalid_json") {
    throw new Error("Expected malformed JSON to be rejected");
  }
});
