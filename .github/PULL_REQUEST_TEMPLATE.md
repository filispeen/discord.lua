### Summary
- Fixes #
- 

### Verification
- [ ] `luacheck --no-unused-args .` passed with 0 warnings / 0 errors
- [ ] Busted test suite passed (`eval "$(luarocks --local path --bin --lua-version=5.1)" && LUA_PATH="./spec/?.lua;./deps/?.lua;./deps/?/init.lua;${LUA_PATH:-}" luvit spec/busted_runner.lua -p _spec.lua -r spec`)
- [ ] CI script unit tests passed (`PYTHONDONTWRITEBYTECODE=1 python3 -m unittest discover -s .github/scripts -p 'test_*.py' -v`) if `.github/scripts/` changed
- [ ] Documentation updated (`docs/`, `mkdocs.yml`, `hooks/seo.py`) if public API or behavior changed
