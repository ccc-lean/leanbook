import Lake
open Lake DSL

package leanbook where
  version := v!"0.4.0"

@[default_target]
lean_lib Leanbook where

@[default_target]
lean_exe leanbook where
  root := `Main
  supportInterpreter := true
