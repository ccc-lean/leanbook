import Lake
open Lake DSL

package leanbook where
  version := v!"0.1.0"

@[default_target]
lean_lib Leanbook where

@[default_target]
lean_exe leanbook where
  root := `Main
  supportInterpreter := true
