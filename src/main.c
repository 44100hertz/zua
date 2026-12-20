#include <limits.h>
#include <stdio.h>
#include "lua.h"
#include "lauxlib.h"
#include "lualib.h"
#include "frontend.h"

/* Return 1 + the largest stored non-negative integer key, or 0 if none exist. */
static lua_Integer span(lua_State *L) {
    lua_Integer max = -1;
    luaL_checktype(L, 1, LUA_TTABLE);
    lua_pushnil(L);
    while (lua_next(L, 1)) {
        if (lua_isinteger(L, -2)) {
            lua_Integer key = lua_tointeger(L, -2);
            if (key > max) {
                max = key;
            }
        }
        lua_pop(L, 1);
    }
    if (max == LUA_MAXINTEGER) {
        luaL_error(L, "table span overflow");
    }
    return max + 1;
}

static int rawspan(lua_State *L) {
    lua_pushinteger(L, span(L));
    return 1;
}

static int rawunpack(lua_State *L) {
    lua_Integer n = span(L);
    if (n > INT_MAX || !lua_checkstack(L, (int)n)) {
        return luaL_error(L, "too many results to unpack");
    }
    for (int i = 0; i < n; ++i) {
        lua_rawgeti(L, 1, i);
    }
    return (int)n;
}

static int run(lua_State *L, int argc, char **argv) {
    const luaL_Reg libs[] = {
        {LUA_GNAME, luaopen_base},
        {LUA_TABLIBNAME, luaopen_table},
        {LUA_MATHLIBNAME, luaopen_math},
        {LUA_STRLIBNAME, luaopen_string},
        {LUA_IOLIBNAME, luaopen_io},
        {LUA_COLIBNAME, luaopen_coroutine},
        {LUA_DBLIBNAME, luaopen_debug},
        {NULL, NULL},
    };
    for (const luaL_Reg *lib = libs; lib->name; ++lib) {
        luaL_requiref(L, lib->name, lib->func, 1);
        lua_pop(L, 1);
    }

    /* Disable Lua's shared string metatable so strings have no method lookup. */
    lua_pushliteral(L, "");
    lua_pushnil(L);
    lua_setmetatable(L, -2);
    lua_pop(L, 1);

    lua_pushcfunction(L, rawspan);
    lua_pushcfunction(L, rawunpack);
    lua_createtable(L, argc - 1, 0);
    for (int i = 1; i < argc; ++i) {
        lua_pushstring(L, argv[i]);
        lua_rawseti(L, -2, i);
    }

    if (luaL_loadbufferx(L, (const char *)frontend, sizeof frontend, "=zua", "t") != LUA_OK) {
        return 1;
    }
    lua_insert(L, -4);
    return lua_pcall(L, 3, 0, 0) != LUA_OK;
}

int main(int argc, char **argv) {
    lua_State *L = luaL_newstate();
    if (!L) {
        return 1;
    }
    int failed = run(L, argc, argv);
    if (failed) {
        const char *message = lua_tostring(L, -1);
        fprintf(stderr, "%s\n", message ? message : "Zua execution failed");
    }
    lua_close(L);
    return failed;
}
