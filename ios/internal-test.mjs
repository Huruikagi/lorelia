// Manual distribution of an already processed, internal-only Lorelia build.
import { createPrivateKey, sign } from "node:crypto";
import { setTimeout as wait } from "node:timers/promises";
import { pathToFileURL } from "node:url";

const app = "6854401361";
const groupName = "Lorelia Internal";
const encode = value => Buffer.from(JSON.stringify(value)).toString("base64url");

function appleClient({ APPLE_API_KEY: kid, APPLE_API_ISSUER: iss, APPLE_API_KEY_CONTENT }) {
  if (!kid || !iss || !APPLE_API_KEY_CONTENT) throw Error("Missing App Store Connect credentials");
  const key = createPrivateKey(APPLE_API_KEY_CONTENT);
  return async (path, data) => {
    const iat = Math.floor(Date.now() / 1000);
    const jwt = encode({ alg: "ES256", kid, typ: "JWT" }) + "." +
      encode({ iss, iat, exp: iat + 120, aud: "appstoreconnect-v1" });
    const signature = sign("sha256", Buffer.from(jwt), { key, dsaEncoding: "ieee-p1363" });
    const method = data ? "POST" : "GET";
    const response = await fetch("https://api.appstoreconnect.apple.com/v1/" + path, {
      method, redirect: "error", signal: AbortSignal.timeout(30000),
      headers: {
        authorization: "Bearer " + jwt + "." + signature.toString("base64url"),
        "content-type": "application/json"
      },
      body: data ? JSON.stringify({ data }) : undefined
    });
    if (response.status !== (data ? 204 : 200)) {
      const code = (await response.json().catch(() => null))?.errors?.[0]?.code;
      throw Error(method + " " + path.split("/")[0] + " HTTP " + response.status +
        (/^[A-Z0-9_.]+$/.test(code) ? " " + code : ""));
    }
    if (!data) return response.json();
  };
}

function only(page, label) {
  if (page.links?.next || page.data.length !== 1) throw Error("Expected exactly one " + label);
  return page.data[0];
}

export async function distribute(api, version, number, publish, pause = wait) {
  if (!/^\d+\.\d+\.\d+$/.test(version) || !/^[1-9]\d*$/.test(number))
    throw Error("Invalid version or build number");
  const query = "builds?filter[app]=" + app + "&filter[version]=" + number +
    "&include=preReleaseVersion,buildBetaDetail";
  const readBuild = async () => {
    const result = await api(query);
    const build = only(result, "matching build");
    const release = result.included.find(item => item.type === "preReleaseVersions");
    const detail = result.included.find(item => item.type === "buildBetaDetails");
    const attr = build.attributes;
    if (release?.attributes.version !== version || release.attributes.platform !== "IOS" ||
        attr.version !== number || attr.processingState !== "VALID" || attr.expired !== false ||
        attr.buildAudienceType !== "INTERNAL_ONLY")
      throw Error("Expected a processed internal-only iOS build of this version");
    return { id: build.id, state: detail?.attributes.internalBuildState };
  };
  const build = await readBuild();
  if (!["READY_FOR_BETA_TESTING", "IN_BETA_TESTING"].includes(build.state))
    throw Error("Build not ready for internal testing: " + build.state);

  const groups = await api("apps/" + app + "/betaGroups?limit=200");
  const group = only({ ...groups, data: groups.data.filter(g => g.attributes.name === groupName) }, groupName);
  if (!group.attributes.isInternalGroup || group.attributes.hasAccessToAllBuilds !== false ||
      group.attributes.publicLinkEnabled) throw Error("Expected a manual internal group");
  const path = "betaGroups/" + group.id + "/relationships/";
  only(await api(path + "betaTesters?limit=2"), "internal tester");
  const linked = async () => {
    const result = await api(path + "builds?limit=200");
    if (result.links?.next) throw Error("Incomplete build list");
    return result.data.some(item => item.id === build.id);
  };

  const added = await linked();
  console.log("Lorelia iOS " + version + " (" + number + "), internal only, " + groupName +
    ", 1 tester, " + build.state + ", linked=" + added);
  if (!publish) return;
  if (!added) await api(path + "builds", [{ type: "builds", id: build.id }]);
  for (let attempt = 0; attempt < 12; ++attempt) {
    if (attempt) await pause(10000);
    if (await linked() && (await readBuild()).state === "IN_BETA_TESTING") {
      console.log("Confirmed membership and IN_BETA_TESTING");
      return;
    }
  }
  throw Error("Distribution not confirmed. Check status before retrying.");
}

if (process.argv[1] && import.meta.url === pathToFileURL(process.argv[1]).href) {
  await distribute(appleClient(process.env), process.env.VERSION, process.env.BUILD_NUMBER,
    process.env.DISTRIBUTE === "true");
}
