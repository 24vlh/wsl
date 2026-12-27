#!/usr/bin/env bash
# Runs the program of the guide without a browser. Every command it can show, for each system and with awkward
# folder names, has to name a real script and real options. So do the examples in the manual.
set -euo pipefail
root=$(cd -- "$(dirname -- "$0")/.." && pwd -P)
area=$(mktemp -d)
trap 'rm -rf -- "$area"' EXIT
cd "$root"

grep -q "default-src 'none'.*connect-src 'none'" Guide.html || { echo 'The guide may load something from the network' >&2; exit 1; }
if grep -nE '\bfetch\(|XMLHttpRequest|WebSocket|<(script|img|link|iframe)[^>]* (src|href)=' Guide.html; then echo 'The guide loads something' >&2; exit 1; fi
sed -n '/^<script>$/,/^<\/script>$/p' Guide.html | sed '1d;$d' > "$area/guide.js"
node --check "$area/guide.js"

cat > "$area/run.js" <<'JSEOF'
'use strict'
const fs=require('fs'),assert=require('assert')
const source=fs.readFileSync(process.argv[2],'utf8')
// The part before "Page parts" needs no page. It holds the choices, the rules and the commands.
const part=source.slice(source.indexOf("const guideVersion="),source.indexOf('// Page parts'))
const guide=new Function(part+';return {systems,commands,rules,layout,firstProblem,readState,settings,use(s){state=s}}')()
const extra={disk:"E:\\Ana's disks\\work.vhdx",diskFolder:'/srv/work',diskSize:'50',diskCopy:'E:\\Backups\\work-1',diskNew:'E:\\new.vhdx',backupTo:'E:\\Backups',backup:"E:\\Backups\\a b'c",
 copyName:'Copy-1',copyTo:'D:\\Copy',moveTo:'E:\\WSL\\linux',include:'projects, .npmrc'}
const shared={project:"D:\\Ana's files\\wsl",newer:'D:\\new\\wsl',gitName:"Ana O'Neil",gitEmail:'ana@example.com',keyFile:'id_ed25519'}
const layouts={plain:{},custom:{parent:"D:\\Ana's Linux/Büro\\",image:'E:\\Images',name:'Work.1',login:'ana'},single:{tools:'E:\\Tools folder',install:'F:\\Linux'}}
const out=[]
for(const id of Object.keys(guide.systems))for(const access of ['Core','Full'])for(const [label,layout] of Object.entries(layouts)){
 const state={system:id,page:'access',shared,systems:{[id]:{access,...extra,...layout}}}
 guide.use(guide.readState(JSON.stringify(state)))
 assert.equal(guide.firstProblem(Object.keys(guide.rules)),undefined,id+' '+label)
 for(const [name,make] of Object.entries(guide.commands))out.push({system:id,name,text:make()})
 out.push({system:id,name:'settings',text:guide.settings()})
}
// What a person may type wrongly
const refused={project:['','relative','D:\\','D:\\a|b','D:\\x.zip','D:\\con\\x','D:\\a&b'],parent:['\\\\server\\x','D:\\a.\\b',"D:\\a\u2019b",'D:\\100%'],name:['-x','a b'],login:['root','Ana','9a'],
 disk:['D:\\x.vhd'],diskFolder:['data','/etc/x','/mnt/c/x','/srv','/a b'],diskSize:['0','1.5','70000'],keyFile:['a/b','x.pub'],include:['../x','/etc'],copyName:['centos10'],backupTo:['D:\\W\\linux\\x'],moveTo:['','D:\\W\\linux']}
for(const [k,values] of Object.entries(refused))for(const v of values){
 const own=['project','keyFile'].includes(k)
 guide.use(guide.readState(JSON.stringify({system:'centos',shared:own?{[k]:v}:{},systems:{centos:{parent:'D:\\W',...(own?{}:{[k]:v})}}})))
 assert(guide.rules[k](k),k+' accepted '+v)
}
// A damaged or foreign saved state starts empty.
for(const text of ['','null','[]','{"system":"x","shared":3}','{'])assert.equal(guide.readState(text).system,'')
// The examples in the manual
for(const line of fs.readFileSync('MANUAL.md','utf8').split('\n'))if(/^(pwsh |& |(sudo )?bash scripts)/.test(line))out.push({system:'centos',name:'The manual',text:line.replace(/^sudo /,'')})
fs.writeFileSync(process.argv[3],JSON.stringify(out))

// Draw every page for every system with stand-ins for the parts of a browser that the guide uses.
const part2=name=>parts[name]??={innerHTML:'',addEventListener(kind,run){this[kind]=run},insertAdjacentHTML(){},querySelector:part2,querySelectorAll:()=>[],setAttribute(){},focus(){}}
const parts={},saved={},listen={}
const article={dataset:{path:'scripts/linux/<system>/wsl-setup.ps1',title:'T',summary:'S'},cloneNode:()=>''}
const page={location:{hash:'',protocol:'https:',pathname:'/wsl/Guide.html'},history:{length:1,replaceState(state,title,to){page.location.hash=to}},localStorage:{getItem:k=>saved[k]??null,setItem(k,v){saved[k]=v}},
 window:{addEventListener(kind,run){listen[kind]=run},scrollTo(){}},
 document:{getElementById:()=>part2('root'),querySelector:()=>({content:{children:[article]}}),createElement:()=>({append(){},querySelectorAll:()=>[],outerHTML:'<article></article>'})}}
new Function(...Object.keys(page),source)(...Object.values(page))
const pages=new Set([...source.matchAll(/^ (\w+):\{group:/gm)].map(m=>m[1])),text=()=>parts['#wPanel'].innerHTML
assert(pages.size>=12&&text().includes('Choose your Linux system'))
const problems=[]
for(const system of ['',...Object.keys(guide.systems)])for(const open of ['https:','file:'])for(const hash of [...pages,'restore afresh','scripts','tool/'+encodeURIComponent(article.dataset.path)].map(h=>h.split(' '))){
 draw(system,open,...hash)
}
// The way back on a new computer uses the old name and folder, and a link that needs a system says so and works afterwards.
draw('ubuntu','file:','restore','afresh')
assert.deepEqual([...text().matchAll(/data-live="command" data-args="(\w+)/g)].map(m=>m[1]),['saveTools','prepare','restoreOld','install'])
guide.use({system:'ubuntu',shared:{},systems:{ubuntu:{parent:'D:\\W',login:'ana',backup:'E:\\B'}}})
assert(guide.commands.restoreOld().endsWith("-Action Restore -Backup 'E:\\B' -Distribution Ubuntu-26.04 -InstallDirectory 'D:\\W\\linux'"),guide.commands.restoreOld())
assert.deepEqual([...new Set(problems)],[])
assert(JSON.parse(saved['wsl-guide-1.0']).system,'The choices were not saved')
function draw(system,open,hash,afresh){
 if(system){
  parts.root.input({target:{type:'text',value:system,dataset:{key:'system'}}})
  parts.root.input({target:{type:'checkbox',checked:!!afresh,dataset:{key:'afresh'}}})
 }
 page.location.protocol=open
 page.location.pathname="/D:/Ana's%20files/wsl/Guide.html"
 page.location.hash='#'+hash
 listen.hashchange()
 const html=text()+parts['#wNav'].innerHTML+parts['#wTabs'].innerHTML+parts['#wActions'].innerHTML,tags=[]
 if(!system&&!/^(tool\/|scripts$)/.test(hash)){
  if(!html.includes('Choose your Linux system'))problems.push(hash+' opens without a system')
  if(hash!=='access'&&(!html.includes('Choose your system first')||page.location.hash!=='#access'))problems.push(hash+' does not say why it needs a system')
 }
 if(/undefined|null|\[object/.test(html))problems.push(system+' '+hash+' shows an empty value')
 for(const [,close,tag] of html.matchAll(/<(\/?)([a-z][a-z0-9]*)[^>]*>/g)){
  if(['input','path','br'].includes(tag))continue
  if(!close)tags.push(tag)
  else if(tags.pop()!==tag){problems.push(system+' '+hash+' has a wrong </'+tag+'>');break}
 }
 if(tags.length)problems.push(system+' '+hash+' does not close '+tags)
 if(system&&hash==='install'&&(open==='file:')===html.includes('data-key="project"'))problems.push('install asks for the folder, although the page knows it, or the other way round')
 for(const [,to] of html.matchAll(/href="#([^"]*)"/g))if(!pages.has(to)&&to!=='scripts'&&!to.startsWith('tool/'))problems.push(hash+' links to '+to)
 for(const [,args] of html.matchAll(/data-live="command" data-args="([^"]*)"/g)){
  const [name,where,...keys]=args.split(' ')
  if(!guide.commands[name]||!['windows','linux'].includes(where)||keys.some(k=>!guide.rules[k]))problems.push(hash+' has a command that does not exist: '+args)
 }
 if(system&&system!=='centos'&&/CentOS10|linux\\centos/.test(text()))problems.push(hash+' shows CentOS for '+system)
}
JSEOF
node "$area/run.js" "$area/guide.js" "$area/commands.json"

# shellcheck disable=SC2016 # PowerShell expands its own variables.
AREA=$area pwsh -NoProfile -NonInteractive -Command '
  $ErrorActionPreference = "Stop"
  $env:USERPROFILE = "C:\Users\Ana"
  $seen = @{}
  foreach ($item in [IO.File]::ReadAllText("$env:AREA/commands.json") | ConvertFrom-Json) {
      $text = $item.text
      if ($item.name -eq "settings") { $null = $text | ConvertFrom-Json; continue }
      if ($text.StartsWith("bash ")) { $script = ($text -split " ")[1] } else {
          $tokens = $errors = $null
          $tree = [Management.Automation.Language.Parser]::ParseInput($text, [ref]$tokens, [ref]$errors)
          if ($errors) { throw "$($item.name): $($errors[0].Message): $text" }
          $command = $tree.EndBlock.Statements[0].PipelineElements[0]
          if ($tree.EndBlock.Statements.Count -ne 1 -or $text.Contains("`n")) { throw "$($item.name) is more than one command" }
          if ($command.GetCommandName() -eq "wsl") { continue }
          # Start.cmd is called itself and passes its options on. Every other script comes after -File.
          $place = if ($text.StartsWith("& ")) { 0 } else { [array]::FindIndex([object[]]$command.CommandElements, [Predicate[object]]{ $args[0].Extent.Text -eq "-File" }) + 1 }
          # Every value except the script itself has to be plain text or the user folder joined with plain text.
          $file = $command.CommandElements[$place].Extent.Text
          $file = if ($file.StartsWith("(Join-Path `$env:USERPROFILE ")) { $env:USERPROFILE + "\" + $command.CommandElements[$place].Find({ $args[0] -is [Management.Automation.Language.StringConstantExpressionAst] -and $args[0].Value -ne "Join-Path" }, $true).Value } else { $command.CommandElements[$place].Value }
          $file = $file.Replace("\", "/")
          $script = if ($file.EndsWith("/Start.cmd")) { "setup.ps1" } else { "scripts/" + ($file -split "/scripts/", 2)[1] }
          if ($script -like "scripts/linux/*" -and $script -notlike "scripts/linux/$($item.system)/*") { throw "$($item.name) uses another system: $text" }
          if (!(Test-Path $script)) { throw "$($item.name) names a script that does not exist: $text" }
          $known = (Get-Command (Resolve-Path $script)).Parameters
          foreach ($part in $command.CommandElements | Select-Object -Skip ($place + 1)) {
              if ($part -is [Management.Automation.Language.CommandParameterAst] -and !$known.ContainsKey($part.ParameterName)) { throw "$($item.name): $script has no -$($part.ParameterName)" }
          }
      }
      if (!(Test-Path $script)) { throw "$($item.name) names a script that does not exist: $text" }
      $seen[$script] = $true
  }
  if ($seen.Count -lt 14) { throw "Only $($seen.Count) scripts were seen" }
  "[guide][OK] Commands for three systems use $($seen.Count) existing scripts and their real options"
'
# The Linux commands with a made-up folder of tools: Bash has to pass each option as one word.
node -e '
const seen=new Set()
for(const c of JSON.parse(require("fs").readFileSync(process.argv[1])))if(c.text.startsWith("bash "))seen.add(c.text)
console.log([...seen].join("\n"))' "$area/commands.json" > "$area/linux.txt"
while IFS= read -r line; do
  mapfile -t words < <(cd /; eval "set -- $line"; printf '%s\n' "$@")
  help=$(bash "${words[1]}" --help)
  for word in "${words[@]:2}"; do
    [[ $help == *"${word%%=*}"* ]] || { echo "${words[1]} has no option ${word%%=*}" >&2; exit 1; }
  done
done < "$area/linux.txt"
grep -q "name='Ana O'\\\\''Neil'" "$area/linux.txt" || { echo 'A name with an apostrophe is not quoted' >&2; exit 1; }
echo '[guide][OK] The Linux commands use real options'
