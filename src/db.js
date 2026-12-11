const {Pool}=require("pg");
if(!process.env.DATABASE_URL) throw new Error("DATABASE_URL is missing");
const pool=new Pool({connectionString:process.env.DATABASE_URL});
pool.on("error",e=>console.error("Database error:",e.message));
module.exports=pool;
