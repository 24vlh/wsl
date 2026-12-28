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
 copyName:'Copy-1',copyTo:'D:\\Copy',moveTo:'E:\\WSL\\linux',include:'projects, .npmrc',keyFolder:"E:\\Ana's keys\\.ssh",
 tarBase:"/home/ana's",tarNames:'my files, .claude',tarFile:"E:\\Ana's backups\\home.tar.gz"}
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
 disk:['D:\\x.vhd'],diskFolder:['data','/etc/x','/mnt/c/x','/srv','/a b'],diskSize:['0','1.5','70000'],keyFile:['a/b','x.pub'],include:['../x','/etc'],copyName:['centos10'],backupTo:['D:\\W\\linux\\x'],moveTo:['','D:\\W\\linux'],
 keyFolder:['','keys','/home/ana'],tarBase:['','/','home/ana','/mnt/e','/proc/1','/srv/../etc','/a"b'],tarNames:['../x','-x','/etc'],tarFile:['','x.tar.gz','E:\\x.zip','/mnt/e/x.tar.gz']}
for(const [k,values] of Object.entries(refused))for(const v of values){
 const own=['project','keyFile'].includes(k)
 guide.use(guide.readState(JSON.stringify({system:'centos',shared:own?{[k]:v}:{},systems:{centos:{parent:'D:\\W',...(own?{}:{[k]:v})}}})))
 assert(guide.rules[k](k),k+' accepted '+v)
}
// The folder with Start is the one that a person enters. Without an entry it is the folder of this page, and never a folder inside a ZIP.
const startFrom=(address,project)=>{
 globalThis.location={protocol:'file:',pathname:address}
 guide.use(guide.readState(JSON.stringify({system:'centos',shared:{project},systems:{}})))
 const said=guide.rules.project('project')||guide.commands.install().split(' -System')[0]
 delete globalThis.location
 return said
}
assert.equal(startFrom("/D:/Tools/wsl/Guide.html",''),"& 'D:\\Tools\\wsl\\Start.cmd'")
assert.equal(startFrom("/D:/Tools/wsl/Guide.html",'D:\\Downloads\\wsl\\'),"& 'D:\\Downloads\\wsl\\Start.cmd'")
assert(startFrom("/C:/Temp/wsl.zip.1/Guide.html",'').includes('inside the ZIP'))
assert.equal(startFrom("/C:/Temp/wsl.zip.1/Guide.html",'D:\\wsl'),"& 'D:\\wsl\\Start.cmd'")
// The commands for single folders, to be run below with real files
const folders=(base,more={})=>{guide.use({system:'centos',shared:{},systems:{centos:{tarFile:'E:\\My backups\\home.tar.gz',tarBase:base,tarNames:'my files, .claude',...more}}})
 assert.equal(guide.firstProblem(['tarFile','tarBase','tarNames']),undefined)}
const tar=[],area=process.argv[4]
folders(area+'/from');tar.push(guide.commands.tarSave(),guide.commands.tarCompare(),guide.commands.tarList())
folders(area+'/to/');tar.push(guide.commands.tarBack())
folders(area+'/to',{tarReplace:true});tar.push(guide.commands.tarBack(),guide.commands.tarDrive())
folders(area+'/from',{tarNames:''});tar.push(guide.commands.tarSave())
fs.writeFileSync(process.argv[5],tar.join('\n')+'\n')
// A damaged or foreign saved state starts empty.
for(const text of ['','null','[]','{"system":"x","shared":3}','{'])assert.equal(guide.readState(text).system,'')
// The examples in the manual
for(const line of fs.readFileSync('MANUAL.md','utf8').split('\n'))if(/^(pwsh |& |wsl |(sudo )?bash scripts)/.test(line))out.push({system:'centos',name:'The manual',text:line.replace(/^sudo /,'')})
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
const picks=['restore afresh','disks diskWay=have','keys keyWay=have','files tarWay=back']
for(const system of ['',...Object.keys(guide.systems)])for(const open of ['https:','file:'])for(const hash of [...pages,...picks,'scripts','tool/'+encodeURIComponent(article.dataset.path)].map(h=>h.split(' '))){
 draw(system,open,...hash)
}
// The way back on a new computer uses the old name and folder, and a link that needs a system says so and works afterwards.
draw('ubuntu','file:','restore','afresh')
assert.deepEqual([...text().matchAll(/data-live="command" data-args="(\w+)/g)].map(m=>m[1]),['saveTools','prepare','restoreOld','install'])
guide.use({system:'ubuntu',shared:{},systems:{ubuntu:{parent:'D:\\W',login:'ana',backup:'E:\\B'}}})
assert(guide.commands.restoreOld().endsWith("-Action Restore -Backup 'E:\\B' -Distribution Ubuntu-26.04 -InstallDirectory 'D:\\W\\linux'"),guide.commands.restoreOld())
// Two ways are a choice between A and B, and each shows only what it needs.
for(const [hash,pick,wanted,other] of [['disks','','diskCreate','diskConnect'],['disks','diskWay=have','diskConnect','diskCreate'],['keys','','keySetup','keyBring'],['keys','keyWay=have','keyBring','keySetup'],['files','','tarSave','tarBack'],['files','tarWay=back','tarBack','tarSave']]){
 draw('debian','file:',hash,pick)
 const first=[...text().matchAll(/type="radio"[^>]*value="(\w+)" (checked)?/g)].map(m=>m[1]+(m[2]?'*':''))
 assert(text().includes('command '.trim()+'" data-args="'+wanted)&&!text().includes('data-args="'+other)&&first.filter(v=>v.endsWith('*')).length===1,hash+' '+pick+' '+first)
}
assert.deepEqual([...new Set(problems)],[])
assert(JSON.parse(saved['wsl-guide-1.0']).system,'The choices were not saved')
function draw(system,open,hash,pick=''){
 if(system){
  parts.root.input({target:{type:'text',value:system,dataset:{key:'system'}}})
  parts.root.input({target:{type:'checkbox',checked:pick==='afresh',dataset:{key:'afresh'}}})
  for(const key of ['diskWay','keyWay','tarWay'])parts.root.input({target:{type:'text',value:pick.startsWith(key+'=')?pick.split('=')[1]:'',dataset:{key}}})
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
 if(system&&hash==='install'&&!html.includes('data-key="project"'))problems.push('install does not ask for the folder with Start')
 if(system&&html.includes('data-live="command')!==html.includes('How do I run a command?'))problems.push(hash+' does not say how to run a command')
 for(const [,to] of html.matchAll(/href="#([^"]*)"/g))if(!pages.has(to)&&to!=='scripts'&&!to.startsWith('tool/'))problems.push(hash+' links to '+to)
 for(const [,args] of html.matchAll(/data-live="command" data-args="([^"]*)"/g)){
  const [name,where,...keys]=args.split(' ')
  if(!guide.commands[name]||!['windows','linux'].includes(where)||keys.some(k=>!guide.rules[k]))problems.push(hash+' has a command that does not exist: '+args)
 }
 if(system&&system!=='centos'&&/CentOS10|linux\\centos/.test(text()))problems.push(hash+' shows CentOS for '+system)
}
JSEOF
mkdir -p "$area/from/my files" "$area/from/.claude" "$area/to/.claude" "$area/drive/My backups"
node "$area/run.js" "$area/guide.js" "$area/commands.json" "$area" "$area/tar.txt"

# The commands for single folders with real files. Here a folder stands for the drive, and the own user for root.
echo one > "$area/from/my files/a.txt"; echo two > "$area/from/.claude/settings"; ln -s settings "$area/from/.claude/link"; chmod 640 "$area/from/.claude/settings"
echo mine > "$area/to/.claude/settings"
folders() {
  local line; line=$(sed -n "$1p" "$area/tar.txt")
  [[ $line == 'wsl -d CentOS10 -u root --exec '* ]] || { echo "Not a command of root: $line" >&2; return 9; }
  line=${line#*--exec } line=${line//\/mnt\/e\//$area/drive/}
  eval "set -- $line"; "$@"
}
[[ -z $(folders 1 2>&1) && -z $(folders 2 2>&1) && $(folders 3) == *'my files/a.txt'*'.claude/settings'* ]]
folders 4; [[ $(<"$area/to/.claude/settings") == mine && $(<"$area/to/my files/a.txt") == one ]] || { echo 'Bringing folders back replaced a file' >&2; exit 1; }
folders 5; [[ $(<"$area/to/.claude/settings") == two && $(stat -c %a "$area/to/.claude/settings") == 640 && $(readlink "$area/to/.claude/link") == settings ]] || { echo 'Bringing folders back did not replace the file' >&2; exit 1; }
echo changed > "$area/from/.claude/settings"; if folders 2 > "$area/said.txt" 2>&1; then echo 'A changed file was not found' >&2; exit 1; fi
grep -q '.claude/settings' "$area/said.txt"
[[ $(sed -n 6p "$area/tar.txt") == 'wsl -d CentOS10 -u root --exec mount -m -t drvfs E: /mnt/e' ]]
folders 7; [[ $(folders 3) == *'./my files/a.txt'* ]] || { echo 'Without names not everything was saved' >&2; exit 1; }
echo '[guide][OK] Single folders are saved, compared and brought back with real files'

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
