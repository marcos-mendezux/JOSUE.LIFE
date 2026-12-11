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
