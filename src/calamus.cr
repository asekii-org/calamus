require "./calamus/app"

# A modal text editor and document pager for the terminal, as widgets and as a program.
module Calamus
  VERSION = {{ `shards version "#{__DIR__}"`.chomp.stringify }}
end
