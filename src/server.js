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
