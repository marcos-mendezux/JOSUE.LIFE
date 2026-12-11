#!/data/data/com.termux/files/usr/bin/bash
set -e
cd "$HOME/JOSUE.LIFE"

echo "Installing JOSUE.LIFE CMS..."

mkdir -p src scripts public/css public/js storage/videos storage/tmp migrations tests

cat > package.json <<'FILE'
{
  "name": "josue-life",
  "version": "1.0.0",
  "private": true,
  "description": "JOSUE.LIFE video platform",
  "main": "src/server.js",
  "scripts": {
    "start": "node src/server.js",
    "dev": "node --watch src/server.js",
    "db:migrate": "node scripts/migrate.js",
    "admin:create": "node scripts/create-admin.js",
    "test": "node --test tests/*.test.js"
  },
  "engines": {"node": ">=22"},
  "dependencies": {
    "bcryptjs": "^3.0.2",
    "connect-pg-simple": "^10.0.0",
    "dotenv": "^16.4.7",
    "express": "^5.1.0",
    "express-rate-limit": "^8.1.0",
    "express-session": "^1.18.2",
    "helmet": "^8.1.0",
    "multer": "^2.0.2",
    "pg": "^8.16.3"
  }
}
FILE

cat > .gitignore <<'FILE'
node_modules/
.env
storage/
*.log
FILE

cat > .env.example <<'FILE'
NODE_ENV=development
PORT=3000
APP_ORIGIN=http://127.0.0.1:3000
DATABASE_URL=postgresql://postgres:YOUR_PASSWORD@127.0.0.1:5432/josue_life
SESSION_SECRET=CHANGE_THIS_TO_A_LONG_RANDOM_SECRET
MAX_VIDEO_MB=250
FILE

cat > migrations/001_initial.sql <<'FILE'
CREATE TABLE IF NOT EXISTS users (
 id BIGSERIAL PRIMARY KEY,
 username VARCHAR(24) UNIQUE NOT NULL,
 email VARCHAR(254) UNIQUE NOT NULL,
 password_hash TEXT NOT NULL,
 role VARCHAR(20) NOT NULL DEFAULT 'creator'
 CHECK(role IN ('admin','creator')),
 status VARCHAR(20) NOT NULL DEFAULT 'active'
 CHECK(status IN ('active','suspended')),
 created_at TIMESTAMPTZ NOT NULL DEFAULT NOW()
);

CREATE TABLE IF NOT EXISTS sessions (
 sid VARCHAR PRIMARY KEY,
 sess JSON NOT NULL,
 expire TIMESTAMP(6) NOT NULL
);
CREATE INDEX IF NOT EXISTS sessions_expire_idx ON sessions(expire);

CREATE TABLE IF NOT EXISTS videos (
 id BIGSERIAL PRIMARY KEY,
 user_id BIGINT NOT NULL REFERENCES users(id),
 title VARCHAR(100) NOT NULL,
 description VARCHAR(2000) NOT NULL DEFAULT '',
 filename VARCHAR(255) NOT NULL,
 mime_type VARCHAR(100) NOT NULL,
 file_size BIGINT NOT NULL,
 status VARCHAR(20) NOT NULL DEFAULT 'pending'
 CHECK(status IN ('pending','approved','rejected')),
 views BIGINT NOT NULL DEFAULT 0,
 created_at TIMESTAMPTZ NOT NULL DEFAULT NOW()
);
CREATE INDEX IF NOT EXISTS videos_status_date_idx
 ON videos(status,created_at DESC);
FILE

cat > src/db.js <<'FILE'
const {Pool}=require("pg");
if(!process.env.DATABASE_URL) throw new Error("DATABASE_URL is missing");
const pool=new Pool({connectionString:process.env.DATABASE_URL});
pool.on("error",e=>console.error("Database error:",e.message));
module.exports=pool;
FILE

cat > scripts/migrate.js <<'FILE'
require("dotenv").config();
const fs=require("node:fs");
const path=require("node:path");
const pool=require("../src/db");

(async()=>{
 const client=await pool.connect();
 try{
  await client.query("CREATE TABLE IF NOT EXISTS schema_migrations(name TEXT PRIMARY KEY, applied_at TIMESTAMPTZ DEFAULT NOW())");
  for(const file of fs.readdirSync(path.join(__dirname,"../migrations")).filter(x=>x.endsWith(".sql")).sort()){
   const found=await client.query("SELECT 1 FROM schema_migrations WHERE name=$1",[file]);
   if(found.rowCount) continue;
   await client.query("BEGIN");
   try{
    await client.query(fs.readFileSync(path.join(__dirname,"../migrations",file),"utf8"));
    await client.query("INSERT INTO schema_migrations(name) VALUES($1)",[file]);
    await client.query("COMMIT");
    console.log("Applied:",file);
   }catch(e){await client.query("ROLLBACK");throw e;}
  }
 }finally{client.release();await pool.end();}
})().catch(e=>{console.error(e.message);process.exit(1);});
FILE

cat > scripts/create-admin.js <<'FILE'
require("dotenv").config();
const bcrypt=require("bcryptjs");
const readline=require("node:readline/promises");
const {stdin,stdout}=require("node:process");
const pool=require("../src/db");

(async()=>{
 const rl=readline.createInterface({input:stdin,output:stdout});
 try{
  const username=(await rl.question("Admin username: ")).trim();
  const email=(await rl.question("Admin email: ")).trim().toLowerCase();
  const password=await rl.question("Admin password (12+ characters): ");
  if(!/^[a-zA-Z0-9_]{3,24}$/.test(username)) throw Error("Invalid username.");
  if(!/^[^\s@]+@[^\s@]+\.[^\s@]+$/.test(email)) throw Error("Invalid email.");
  if(password.length<12||password.length>128) throw Error("Password must be 12-128 characters.");
  const hash=await bcrypt.hash(password,12);
  await pool.query("INSERT INTO users(username,email,password_hash,role) VALUES($1,$2,$3,'admin')",[username,email,hash]);
  console.log("Admin account created.");
 }finally{rl.close();await pool.end();}
})().catch(e=>{console.error(e.message);process.exit(1);});
FILE

cat > src/server.js <<'FILE'
require("dotenv").config();
const express=require("express");
const session=require("express-session");
const PgSession=require("connect-pg-simple")(session);
const helmet=require("helmet");
const rateLimit=require("express-rate-limit");
const multer=require("multer");
const bcrypt=require("bcryptjs");
const crypto=require("node:crypto");
const fs=require("node:fs");
const path=require("node:path");
const pool=require("./db");

const app=express();
const PORT=Number(process.env.PORT)||3000;
const root=path.join(__dirname,"..");
const storage=path.join(root,"storage/videos");
fs.mkdirSync(storage,{recursive:true});

if(!process.env.SESSION_SECRET||process.env.SESSION_SECRET.length<32){
 throw new Error("Set SESSION_SECRET to a random secret of at least 32 characters.");
}

app.disable("x-powered-by");
app.use(helmet({
 contentSecurityPolicy:{
  directives:{
   defaultSrc:["'self'"],
   styleSrc:["'self'","'unsafe-inline'"],
   scriptSrc:["'self'"],
   imgSrc:["'self'","data:"],
   mediaSrc:["'self'"],
   objectSrc:["'none'"],
   frameAncestors:["'none'"]
  }
 }
}));
app.use(express.urlencoded({extended:false,limit:"20kb"}));
app.use(express.json({limit:"20kb"}));
app.use(session({
 store:new PgSession({pool,tableName:"sessions",createTableIfMissing:false}),
 secret:process.env.SESSION_SECRET,
 resave:false,
 saveUninitialized:false,
 cookie:{
  httpOnly:true,
  sameSite:"lax",
  secure:process.env.NODE_ENV==="production",
  maxAge:1000*60*60*24*7
 }
}));

const loginLimit=rateLimit({windowMs:15*60*1000,limit:10,standardHeaders:true,legacyHeaders:false});
const uploadLimit=rateLimit({windowMs:60*60*1000,limit:10,standardHeaders:true,legacyHeaders:false});

function escape(s=""){
 return String(s).replace(/[&<>"']/g,c=>({"&":"&amp;","<":"&lt;",">":"&gt;",'"':"&quot;","'":"&#39;"}[c]));
}
function page(title,body,user=null){
 return `<!doctype html><html lang="en"><head><meta charset="utf-8"><meta name="viewport" content="width=device-width,initial-scale=1"><title>${escape(title)} | JOSUE.LIFE</title><link rel="stylesheet" href="/css/style.css"></head><body><header><a class="brand" href="/">JOSUE.LIFE</a><nav><a href="/">Home</a>${user?'<a href="/upload">Upload</a>':''}${user?.role==="admin"?'<a href="/admin">Admin</a>':''}${user?'<form class="inline" method="post" action="/logout"><button>Log out</button></form>':'<a href="/login">Login</a><a href="/register">Register</a>'}</nav></header><main>${body}</main><footer>JOSUE.LIFE · Your video community</footer></body></html>`;
}
async function currentUser(req){
 if(!req.session.userId)return null;
 const r=await pool.query("SELECT id,username,role,status FROM users WHERE id=$1",[req.session.userId]);
 const u=r.rows[0];
 if(!u||u.status!=="active"){req.session.destroy(()=>{});return null;}
 return u;
}
function requireAuth(req,res,next){
 currentUser(req).then(u=>{if(!u)return res.redirect("/login");req.user=u;next();}).catch(next);
}
function requireAdmin(req,res,next){
 requireAuth(req,res,()=>{if(req.user.role!=="admin")return res.status(403).send("Forbidden");next();});
}
function csrf(req){
 if(!req.session.csrf)req.session.csrf=crypto.randomBytes(24).toString("hex");
 return `<input type="hidden" name="_csrf" value="${req.session.csrf}">`;
}
app.use((req,res,next)=>{
 if(["POST","PUT","PATCH","DELETE"].includes(req.method)){
  const sent=req.body?._csrf;
  if(!sent||sent!==req.session.csrf)return res.status(403).send("Invalid form token. Go back and try again.");
 }
 next();
});

const disk=multer.diskStorage({
 destination:(req,file,cb)=>cb(null,storage),
 filename:(req,file,cb)=>cb(null,crypto.randomUUID()+path.extname(file.originalname).toLowerCase())
});
const upload=multer({
 storage:disk,
 limits:{fileSize:(Number(process.env.MAX_VIDEO_MB)||250)*1024*1024,files:1},
 fileFilter:(req,file,cb)=>{
  const allowed=["video/mp4","video/webm","video/ogg"];
  if(!allowed.includes(file.mimetype))return cb(new Error("Only MP4, WebM, and OGG video files are accepted."));
  cb(null,true);
 }
});

app.get("/",async(req,res,next)=>{
 try{
  const user=await currentUser(req);
  const videos=await pool.query("SELECT v.id,v.title,v.description,v.views,v.created_at,u.username FROM videos v JOIN users u ON u.id=v.user_id WHERE v.status='approved' ORDER BY v.created_at DESC LIMIT 40");
  const cards=videos.rows.map(v=>`<article class="video"><a href="/watch/${v.id}"><div class="thumb">▶</div><h3>${escape(v.title)}</h3></a><p>${escape(v.username)} · ${v.views} views</p><p>${escape(v.description.slice(0,120))}</p></article>`).join("");
  res.send(page("Home",`<section class="hero"><p class="eyebrow">VIDEO COMMUNITY</p><h1>Discover and share videos.</h1><p>A place for creators, clips, and community.</p>${user?'<a class="button" href="/upload">Upload a video</a>':'<a class="button" href="/register">Join the community</a>'}</section><h2>Latest videos</h2><section class="grid">${cards||"<p>No published videos yet.</p>"}</section>`,user));
 }catch(e){next(e);}
});

app.get("/register",async(req,res)=>{
 res.send(page("Register",`<h1>Create account</h1><form method="post" action="/register">${csrf(req)}<label>Username<input name="username" required minlength="3" maxlength="24" pattern="[A-Za-z0-9_]+"></label><label>Email<input name="email" type="email" required maxlength="254"></label><label>Password<input name="password" type="password" required minlength="12" maxlength="128"></label><button>Create account</button></form>`));
});
app.post("/register",loginLimit,async(req,res,next)=>{
 try{
  const username=String(req.body.username||"").trim();
  const email=String(req.body.email||"").trim().toLowerCase();
  const password=String(req.body.password||"");
  if(!/^[a-zA-Z0-9_]{3,24}$/.test(username)||!/^[^\s@]+@[^\s@]+\.[^\s@]+$/.test(email)||password.length<12||password.length>128)return res.status(400).send("Invalid registration details.");
  const hash=await bcrypt.hash(password,12);
  await pool.query("INSERT INTO users(username,email,password_hash) VALUES($1,$2,$3)",[username,email,hash]);
  res.redirect("/login");
 }catch(e){if(e.code==="23505")return res.status(409).send("Username or email already exists.");next(e);}
});
app.get("/login",req=>{});
app.get("/login",(req,res)=>res.send(page("Login",`<h1>Welcome back</h1><form method="post" action="/login">${csrf(req)}<label>Email<input name="email" type="email" required></label><label>Password<input name="password" type="password" required></label><button>Login</button></form>`)));
app.post("/login",loginLimit,async(req,res,next)=>{
 try{
  const r=await pool.query("SELECT * FROM users WHERE email=$1",[String(req.body.email||"").trim().toLowerCase()]);
  const u=r.rows[0];
  if(!u||u.status!=="active"||!await bcrypt.compare(String(req.body.password||""),u.password_hash))return res.status(401).send("Incorrect login details.");
  req.session.regenerate(err=>{if(err)return next(err);req.session.userId=u.id;req.session.csrf=crypto.randomBytes(24).toString("hex");res.redirect("/");});
 }catch(e){next(e);}
});
app.post("/logout",requireAuth,(req,res)=>req.session.destroy(()=>res.redirect("/")));

app.get("/upload",requireAuth,(req,res)=>res.send(page("Upload",`<h1>Upload a video</h1><p>Uploads are reviewed before appearing publicly.</p><form method="post" action="/upload" enctype="multipart/form-data">${csrf(req)}<label>Title<input name="title" required maxlength="100"></label><label>Description<textarea name="description" maxlength="2000"></textarea></label><label>Video file<input name="video" type="file" accept="video/mp4,video/webm,video/ogg" required></label><button>Submit video</button></form>`,req.user)));
app.post("/upload",requireAuth,uploadLimit,(req,res,next)=>{
 upload.single("video")(req,res,async err=>{
  if(err)return res.status(400).send(escape(err.message));
  try{
   if(!req.file)return res.status(400).send("Choose a video file.");
   const title=String(req.body.title||"").trim();
   const description=String(req.body.description||"").trim();
   if(!title||title.length>100||description.length>2000){fs.unlinkSync(req.file.path);return res.status(400).send("Invalid title or description.");}
   await pool.query("INSERT INTO videos(user_id,title,description,filename,mime_type,file_size) VALUES($1,$2,$3,$4,$5,$6)",[req.user.id,title,description,req.file.filename,req.file.mimetype,req.file.size]);
   res.redirect("/my-videos");
  }catch(e){if(req.file&&fs.existsSync(req.file.path))fs.unlinkSync(req.file.path);next(e);}
 });
});
app.get("/my-videos",requireAuth,async(req,res,next)=>{
 try{
  const r=await pool.query("SELECT id,title,status,created_at FROM videos WHERE user_id=$1 ORDER BY created_at DESC",[req.user.id]);
  res.send(page("My videos",`<h1>My videos</h1>${r.rows.map(v=>`<article><strong>${escape(v.title)}</strong> — ${escape(v.status)}</article>`).join("")||"<p>No uploads yet.</p>"}`,req.user));
 }catch(e){next(e);}
});
app.get("/watch/:id",async(req,res,next)=>{
 try{
  const r=await pool.query("SELECT v.*,u.username FROM videos v JOIN users u ON u.id=v.user_id WHERE v.id=$1 AND v.status='approved'",[req.params.id]);
  const v=r.rows[0];if(!v)return res.status(404).send("Video not found.");
  await pool.query("UPDATE videos SET views=views+1 WHERE id=$1",[v.id]);
  const user=await currentUser(req);
  res.send(page(v.title,`<h1>${escape(v.title)}</h1><video class="player" controls playsinline src="/media/${v.id}"></video><p>By ${escape(v.username)} · ${v.views+1} views</p><p>${escape(v.description)}</p>`,user));
 }catch(e){next(e);}
});
app.get("/media/:id",async(req,res,next)=>{
 try{
  const r=await pool.query("SELECT filename,mime_type FROM videos WHERE id=$1 AND status='approved'",[req.params.id]);
  if(!r.rowCount)return res.sendStatus(404);
  const file=path.join(storage,r.rows[0].filename);
  if(!fs.existsSync(file))return res.sendStatus(404);
  res.type(r.rows[0].mime_type);
  res.sendFile(file);
 }catch(e){next(e);}
});

app.get("/admin",requireAdmin,async(req,res,next)=>{
 try{
  const r=await pool.query("SELECT v.id,v.title,v.status,v.created_at,u.username FROM videos v JOIN users u ON u.id=v.user_id ORDER BY v.created_at DESC LIMIT 100");
  const rows=r.rows.map(v=>`<tr><td>${v.id}</td><td>${escape(v.title)}</td><td>${escape(v.username)}</td><td>${escape(v.status)}</td><td><form method="post" action="/admin/video/${v.id}/approve">${csrf(req)}<button>Approve</button></form><form method="post" action="/admin/video/${v.id}/reject">${csrf(req)}<button>Reject</button></form><form method="post" action="/admin/video/${v.id}/delete">${csrf(req)}<button class="danger">Delete</button></form></td></tr>`).join("");
  res.send(page("Admin CMS",`<h1>Administration</h1><p>Review submissions and manage published videos.</p><table><thead><tr><th>ID</th><th>Title</th><th>Creator</th><th>Status</th><th>Actions</th></tr></thead><tbody>${rows}</tbody></table>`,req.user));
 }catch(e){next(e);}
});
for(const action of ["approve","reject","delete"]){
 app.post(`/admin/video/:id/${action}`,requireAdmin,async(req,res,next)=>{
  try{
   const r=await pool.query("SELECT filename FROM videos WHERE id=$1",[req.params.id]);
   if(!r.rowCount)return res.sendStatus(404);
   if(action==="delete"){
    await pool.query("DELETE FROM videos WHERE id=$1",[req.params.id]);
    const f=path.join(storage,r.rows[0].filename);if(fs.existsSync(f))fs.unlinkSync(f);
   }else{
    await pool.query("UPDATE videos SET status=$1 WHERE id=$2",[action==="approve"?"approved":"rejected",req.params.id]);
   }
   res.redirect("/admin");
  }catch(e){next(e);}
 });
}

app.use(express.static(path.join(root,"public")));
app.use((err,req,res,next)=>{
 console.error(err.message);
 if(res.headersSent)return next(err);
 res.status(500).send("Something went wrong. Please try again.");
});
app.listen(PORT,"0.0.0.0",()=>console.log(`JOSUE.LIFE running on port ${PORT}`));
FILE

cat > public/css/style.css <<'FILE'
:root{color-scheme:dark;--bg:#101010;--panel:#191919;--gold:#c5a059;--muted:#aaa}
*{box-sizing:border-box}
body{margin:0;background:var(--bg);color:#eee;font:16px system-ui,sans-serif}
header{display:flex;align-items:center;justify-content:space-between;padding:18px 5%;background:#080808;border-bottom:1px solid #292929}
a{color:inherit;text-decoration:none}
.brand{font-size:23px;font-weight:900;letter-spacing:1px;color:var(--gold)}
nav{display:flex;gap:18px;align-items:center;flex-wrap:wrap}
nav a,button{color:var(--gold)}
main{max-width:1150px;margin:40px auto;padding:0 22px;min-height:70vh}
.hero{padding:65px 35px;background:linear-gradient(120deg,#242018,#111);border:1px solid #40351f;border-radius:12px;margin-bottom:40px}
h1{font-size:clamp(30px,5vw,52px);margin:10px 0}
h2{margin-top:35px}
.eyebrow{color:var(--gold);letter-spacing:3px}
.button,button{display:inline-block;background:#c5a059;color:#111;border:0;border-radius:5px;padding:11px 17px;font-weight:700;cursor:pointer}
.button{margin-top:15px}
form{max-width:520px;background:var(--panel);padding:22px;border-radius:9px;margin:20px 0}
form.inline{display:inline;background:none;padding:0;margin:0}
label{display:block;margin:15px 0;color:var(--muted)}
input,textarea{display:block;width:100%;margin-top:7px;padding:12px;background:#090909;color:white;border:1px solid #444;border-radius:5px}
textarea{min-height:100px}
.grid{display:grid;grid-template-columns:repeat(auto-fill,minmax(230px,1fr));gap:20px}
.video{background:var(--panel);padding:12px;border-radius:8px}
.thumb{height:135px;background:#29251e;display:grid;place-items:center;color:var(--gold);font-size:35px;border-radius:5px}
.video p,article p{color:var(--muted)}
.player{width:100%;max-height:70vh;background:#000}
table{width:100%;border-collapse:collapse;background:var(--panel);font-size:14px}
td,th{padding:12px;border-bottom:1px solid #333;text-align:left}
td form{display:inline-block;padding:3px;margin:2px;background:none}
.danger{background:#9c3939;color:white}
footer{text-align:center;padding:30px;color:#777;border-top:1px solid #292929}
@media(max-width:600px){header{align-items:flex-start;gap:15px;flex-direction:column}nav{gap:12px}.hero{padding:35px 20px}}
FILE

cat > tests/basic.test.js <<'FILE'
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
FILE

cat > README.md <<'FILE'
# JOSUE.LIFE

General-purpose video sharing platform and CMS.

## Setup

1. Copy `.env.example` to `.env`.
2. Configure PostgreSQL and DATABASE_URL.
3. Set a unique SESSION_SECRET (at least 32 characters).
4. Run `npm install`.
5. Run `npm run db:migrate`.
6. Run `npm run admin:create`.
7. Run `npm test`.
8. Run `npm start`.

Open http://127.0.0.1:3000

Uploads are private until approved by an administrator.
Use HTTPS, secure backups, upload scanning, and production-grade storage before public deployment.
FILE

echo "Installing dependencies..."
npm install

echo
echo "JOSUE.LIFE files created."
echo "Next: configure .env, then migrate the database."
