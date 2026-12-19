// Run with a development Node installation. The packaged app uses its own runtime.
import { createServer } from 'node:http'
import { spawn } from 'node:child_process'
import { mkdirSync, mkdtempSync, writeFileSync, rmSync } from 'node:fs'
import { tmpdir } from 'node:os'
import { join, resolve } from 'node:path'
import { once } from 'node:events'
import assert from 'node:assert/strict'

const dir = resolve(process.argv[2])
const profile = mkdtempSync(join(tmpdir(), 'dsh-test-'))
const requests = []
const server = createServer(async (req, res) => {
  if (req.url === '/v1/models') return res.end(JSON.stringify({object:'list',data:[{id:'deepseek-chat',object:'model',owned_by:'local'}]}))
  if (req.url !== '/v1/chat/completions') return res.writeHead(404).end()
  let body = ''
  for await (const chunk of req) body += chunk
  const input = JSON.parse(body)
  requests.push(input.model)
  const base = {id:'chatcmpl-test', model:input.model, created:Math.floor(Date.now()/1000)}
  const message = {role:'assistant',content:'DSH_OFFLINE_OK'}
  if (!input.stream) {
    res.writeHead(200, {'content-type':'application/json'})
    res.end(JSON.stringify({...base,object:'chat.completion',choices:[{index:0,message,finish_reason:'stop'}]}))
    return
  }
  res.writeHead(200, {'content-type':'text/event-stream'})
  for (const delta of [message, {}]) {
    const choices = [{index:0, delta, finish_reason:delta.content ? null : 'stop'}]
    res.write('data: '+JSON.stringify({...base,object:'chat.completion.chunk',choices})+'\n\n')
  }
  res.end('data: [DONE]\n\n')
})
server.listen(0,'127.0.0.1')
await once(server,'listening')
try {
  const route = {
    displayName:'Offline test',apiKeyEnv:'DSH_TEST_KEY',api:'openai-completions',
    baseURL:'http://127.0.0.1:'+server.address().port+'/v1',
    models:[{id:'deepseek-chat',name:'Test',contextWindow:131072,maxTokens:8192}]
  }
  const headless = join(profile,'profiles','headless')
  mkdirSync(headless,{recursive:true})
  writeFileSync(join(headless,'cordis.patch.yml'),JSON.stringify([
    {id:'llm-pi-ai',name:'@deepseek-ai/dsh-llm-pi-ai',config:{providers:{intranet:route}}},
    {id:'agent-default-model',name:'@deepseek-ai/dsh-agent-default-model',config:{provider:'intranet',model:'deepseek-chat'}}
  ],null,2))
  const env = Object.fromEntries(Object.entries(process.env).filter(([k]) =>
    /^(systemroot|windir|comspec|temp|tmp|pathext|processor_architecture|number_of_processors)$/i.test(k)))
  Object.assign(env, {
    PATH:process.env.SystemRoot+'\\System32;'+process.env.SystemRoot,
    DSH_HOME:profile, USERPROFILE:profile, APPDATA:profile, LOCALAPPDATA:profile,
    DSH_TEST_KEY:'local-only', ELECTRON_RUN_AS_NODE:'1', DSH_TELEMETRY_DISABLED:'1',
    npm_config_offline:'true', HTTP_PROXY:'http://127.0.0.1:1', HTTPS_PROXY:'http://127.0.0.1:1', NO_PROXY:'127.0.0.1,localhost'
  })
  const proc = spawn(join(dir,'DeepSeek Harness.exe'),['--expose-internals',
    join(dir,'resources/app.asar/dsh/node_modules/@deepseek-ai/dsh-desktop-host/lib/cli.js'),
    'headless','Reply briefly to this local test.'],{env,cwd:profile,windowsHide:true,timeout:150000})
  let output = ''
  proc.stdout.on('data',data=>{output+=data})
  proc.stderr.pipe(process.stderr)
  const [code] = await once(proc,'close')
  console.log({code, requests, output:output.slice(-500)})
  assert.equal(code,0)
  assert.ok(requests.includes('deepseek-chat'))
  assert.match(output,/DSH_OFFLINE_OK/)
} finally {
  server.close()
  rmSync(profile,{recursive:true,force:true,maxRetries:5,retryDelay:250})
}
