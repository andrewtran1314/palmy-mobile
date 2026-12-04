// Vitest runs under plain Node, where the "cloudflare:workers" module does not
// exist; this shim stands in for the runtime's DurableObject base class.
export class DurableObject<E = unknown> {
  constructor(public ctx: DurableObjectState, public env: E) {}
}
