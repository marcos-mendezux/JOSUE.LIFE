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
