# Oráculo para ci/guards/oracle/compare.py: usa Ripper.lex (el lexer real de Ruby) y escribe, por archivo, el texto con
# comentarios y CONTENIDO de cadenas/heredocs/regex en blanco. Uso: ruby oracle_ripper.ruby <raiz> <salida.json> < lista_de_archivos

require 'ripper'; require 'json'
root=ARGV[0]; out={}
STDIN.read.split("\n").each do |f|
  src=File.read(File.join(root,f), encoding: 'UTF-8') rescue next
  next unless src.valid_encoding?
  lines=src.lines
  toks=Ripper.lex(src) rescue next
  # blank per (line, charcol) -> Ripper cols are byte offsets
  res=lines.map{|l| l.dup.force_encoding('BINARY')}
  toks.each do |(ln,col),type,str,_|
    next unless [:on_comment,:on_tstring_content,:on_embdoc_beg,:on_embdoc,:on_embdoc_end].include?(type)
    s=str.dup.force_encoding('BINARY'); parts=s.split("\n",-1)
    parts.each_with_index do |pt,i|
      l=ln-1+i; c= i==0 ? col : 0
      next if l>=res.size
      (c...c+pt.bytesize).each{|k| res[l].setbyte(k,32) if k<res[l].bytesize && res[l].getbyte(k)!=10}
    end
  end
  out[f]=res.map{|l| l.force_encoding('UTF-8').scrub('?')}.join
end
File.write(ARGV[1],JSON.generate(out))
