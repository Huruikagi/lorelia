import test from "node:test";
import assert from "node:assert/strict";
import { distribute } from "./internal-test.mjs";

function fixture() {
  const build = { version: "1101", processingState: "VALID", expired: false, buildAudienceType: "INTERNAL_ONLY" };
  const group = { name: "Lorelia Internal", isInternalGroup: true, hasAccessToAllBuilds: false };
  const detail = { internalBuildState: "READY_FOR_BETA_TESTING" };
  const testers = [{ id: "tester" }];
  const writes = [];
  const api = async (path, data) => {
    if (data) {
      writes.push({ path, data });
      detail.internalBuildState = "IN_BETA_TESTING";
      return;
    }
    if (path.startsWith("builds?filter[app]=6854401361&filter[version]=1101&")) return {
      data: [{ id: "build", attributes: build }],
      included: [
        { type: "preReleaseVersions", attributes: { version: "0.9.0", platform: "IOS" } },
        { type: "buildBetaDetails", attributes: detail }
      ]
    };
    if (path.startsWith("apps/6854401361/betaGroups?")) return { data: [{ id: "group", attributes: group }] };
    if (path.includes("/betaTesters?")) return { data: testers };
    if (path.includes("/builds?")) return { data: writes[0]?.data ?? [] };
    assert.fail(path);
  };
  return { build, group, detail, testers, writes, run: (publish = true, version = "0.9.0") =>
    distribute(api, version, "1101", publish, async () => {}) };
}

test("checks without writing, adds only the requested build, and safely rechecks", async t => {
  // Keep simulated success messages out of the real distribution log.
  t.mock.method(console, "log", () => {});
  const f = fixture();
  await f.run(false);
  assert.equal(f.writes.length, 0);
  await f.run();
  await f.run();
  assert.deepEqual(f.writes, [
    { path: "betaGroups/group/relationships/builds", data: [{ type: "builds", id: "build" }] }
  ]);
});

test("stops before writing on unexpected build, group or tester count", async () => {
  for (const change of [
    f => f.group.isInternalGroup = false,
    f => f.group.hasAccessToAllBuilds = true,
    f => f.group.name = "Different group",
    f => f.testers.push({ id: "another" }),
    f => f.build.buildAudienceType = "APP_STORE_ELIGIBLE",
    f => f.build.processingState = "PROCESSING",
    f => f.build.expired = true,
    f => f.detail.internalBuildState = "MISSING_EXPORT_COMPLIANCE"
  ]) {
    const f = fixture();
    change(f);
    await assert.rejects(f.run());
    assert.equal(f.writes.length, 0);
  }
  const f = fixture();
  await assert.rejects(f.run(true, "0.8.0"));
  assert.equal(f.writes.length, 0);
});
