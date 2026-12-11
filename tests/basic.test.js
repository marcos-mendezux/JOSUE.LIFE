const test=require("node:test");
const assert=require("node:assert/strict");
test("video MIME allowlist is limited to supported formats",()=>{
 const allowed=["video/mp4","video/webm","video/ogg"];
 assert.equal(allowed.includes("video/mp4"),true);
 assert.equal(allowed.includes("application/x-msdownload"),false);
});
test("username policy rejects unsafe characters",()=>{
 const valid=s=>/^[a-zA-Z0-9_]{3,24}$/.test(s);
 assert.equal(valid("creator_123"),true);
 assert.equal(valid("<script>"),false);
});
