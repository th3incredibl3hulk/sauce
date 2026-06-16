---
name: hydrate_store_double
description: When graph package tests need a configurable store.Store double with error injection, use a struct with function-field callbacks that delegates to FakeStore — not embedding or testify mocks
type: feedback
---

For tests in `internal/graph/` that need a `store.Store` test double with error injection (e.g. ListNodes returns error), define a `hydrateStore` struct in the test file with:
- An embedded `*store.FakeStore` for happy-path delegation
- Function-field overrides for the specific methods that need error injection

This pattern is necessary because `graph` package tests are in `package graph` (not `package store`), so they cannot access FakeStore internals directly. The function-field pattern keeps the test double minimal and explicit.

**Why:** Go does not support method overriding via embedding. Only the function-field approach allows per-test method replacement without testify/gomock.

**How to apply:** Any future `internal/graph/` test that needs store error injection should follow the `hydrateStore` pattern in `hydrate_test.go`.
