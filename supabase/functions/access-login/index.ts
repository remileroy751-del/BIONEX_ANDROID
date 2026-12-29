import { createClient } from 'https://esm.sh/@supabase/supabase-js@2';
const cors={ 'Access-Control-Allow-Origin':'*','Access-Control-Allow-Headers':'authorization, x-client-info, apikey, content-type' };
Deno.serve(async(req)=>{
 if(req.method==='OPTIONS')return new Response('ok',{headers:cors});
 try{
  const {code}=await req.json(); if(!/^[A-Z0-9]{4}$/.test(String(code||'').toUpperCase()))throw new Error('Code invalide.');
  const admin=createClient(Deno.env.get('SUPABASE_URL')!,JSON.parse(Deno.env.get('SUPABASE_SECRET_KEYS')||'{}').default||Deno.env.get('SUPABASE_SERVICE_ROLE_KEY')!);
  const {data:found,error}=await admin.rpc('bionex_lookup_access_code',{p_code:String(code).toUpperCase()});
  if(error||!found?.length||!found[0].is_active)throw new Error('Code invalide ou accès bloqué par le Super Admin.');
  const {data:link,error:linkError}=await admin.auth.admin.generateLink({type:'magiclink',email:found[0].email});
  if(linkError||!link?.properties?.hashed_token)throw new Error('Impossible de créer la session.');
  return new Response(JSON.stringify({token_hash:link.properties.hashed_token}),{headers:{...cors,'Content-Type':'application/json'}});
 }catch(e){return new Response(JSON.stringify({error:e.message}),{status:400,headers:{...cors,'Content-Type':'application/json'}})}
});
