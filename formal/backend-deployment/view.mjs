export const title = "Backend deployment publication protocol";

const installer = (v, i) => {
  const complete = v.complete[i] ? (v.exists[i] ? " complete-candidate" : " deleted-candidate") : "";
  const staged = v.pc[i] === "download" ? ` staged-${v.staged[i]}` : "";
  return `I${i} ${v.pc[i]}${staged}${complete}`;
};

export const state = (v) => {
  const live = v.shimmed ? `release ${v.visibleFiles[1]} live` : "legacy files live";
  const link = v.shimmed ? "" : `, link ${v.active}`;
  const lock = v.lock === 0 ? "lock free" : `lock I${v.lock}`;
  return `${live}${link}; ${installer(v, 1)}; ${installer(v, 2)}; ${lock}`;
};

export const group = (v) => (v.shimmed ? "release layout" : "legacy migration");

export const colors = {
  "release layout": "teal",
  "legacy migration": "tan",
};

export const step = (action) => ({
  Start: "an installer starts",
  Acquire: "the installer takes the deployment lock",
  DownloadFile: "one backend file finishes downloading into staging",
  FailDownload: "a download fails and staging is discarded",
  RenameRelease: "the complete staging directory becomes a release",
  PublishEarly: "the release link is published before staging is complete",
  PublishBeforeShim: "the current-release link moves before the shim exists",
  PublishToLive: "the current-release link atomically switches the live set",
  InstallShim: "the import shim atomically starts using releases",
  Crash: "the installer crashes",
  CleanupCandidate: "cleanup removes only an inactive release candidate",
  Terminal: null,
})[action];
