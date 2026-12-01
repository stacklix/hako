import { build } from 'esbuild';
import { copyFile } from 'node:fs/promises';
await build({entryPoints:['engine.js'],bundle:true,format:'iife',globalName:'HakoMihomoConfig',target:'es2022',minify:true,outfile:'../../Hako/Resources/mihomo-config-engine.js'});
await copyFile('node_modules/yaml/LICENSE','../../Hako/Resources/Yaml-LICENSE.txt');
