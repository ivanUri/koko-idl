// Run: node conformance/extract.mjs index.bs > conformance/spec-inventory.json
import {readFileSync} from "node:fs";
export function extract(s, pin) {
 const groups={}; const add=(g,id,name,offset,extra={})=>{(groups[g]??=[]).push({id,name,line:s.slice(0,offset).split("\n").length, ...extra,status:"UNAUDITED"});};
 const clean=x=>x.replace(/<[^>]+>/g,"").replace(/&lt;/g,"<").replace(/&gt;/g,">").replace(/&amp;/g,"&");
 const heads=[...s.matchAll(/^<h([23456])\b([^>]*)>(.*?)<\/h\1>/gm)];
 const section=i=>{let h=heads.filter(x=>x.index<=i).at(-1);return h?.[2].match(/\bid=(?:"([^"]+)"|([^\s>]+))/)?.slice(1).find(Boolean)??null;};
 let parent="";
 for(const h of heads){const id=h[2].match(/\bid=(?:"([^"]+)"|([^\s>]+))/)?.slice(1).find(Boolean);if(!id)continue; if(+h[1]===3)parent=id; const g=/\bextended-attribute\b/.test(h[2])?"extended_attributes":parent==="idl-types"&&+h[1]===4?"types":parent==="js-type-mapping"&&+h[1]>=4?"js_type_mapping_sections": "sections";add(g,id,clean(h[3]),h.index);}
 for(const m of s.matchAll(/<pre\b[^>]*id="prod-([^"]+)"[^>]*>([\s\S]*?)<\/pre>/g)){const alternatives=m[2].trim().split("\n").slice(1).filter(x=>x.trim());add("grammar",m[1],m[1],m.index,{anchor:"prod-"+m[1],alternative_count:alternatives.length});}
 for(const m of s.matchAll(/<td id="prod-([^"]+)"><emu-t class="regex">([^<]+)<\/emu-t><\/td>/g))add("lexical",m[1],m[2],m.index,{anchor:"prod-"+m[1]});
 for(const m of s.matchAll(/<div\b[^>]*\balgorithm(?:=("[^"]*"|'[^']*'|[^\s>]+))?[^>]*>/g)){const name=m[1]?.replace(/^["']|["']$/g,"")??null;const id=m[0].match(/\bid="([^"]+)"/)?.[1];add("algorithm_blocks",id??"algorithm-line-"+s.slice(0,m.index).split("\n").length,name??"(unnamed algorithm block)",m.index,{section:section(m.index),anchor:id??null,classification:"REVIEW_NORMATIVITY"});}
 return {source:{repository:"https://github.com/whatwg/webidl",commit:pin,path:"index.bs"},scope:"Structural extraction; algorithm blocks include examples; prose constraints and individual steps require review. No aggregate completion percentage.",counts:Object.fromEntries(Object.entries(groups).map(([k,v])=>[k,v.length])),groups};
}
if(process.argv[2]) console.log(JSON.stringify(extract(readFileSync(process.argv[2],"utf8"),"99ebca57cfef5f0e751c4171e46bff011b52278d"),null,2));
