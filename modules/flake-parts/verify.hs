{-# LANGUAGE ImportQualifiedPost #-}
{-# LANGUAGE OverloadedStrings #-}
{-# LANGUAGE StrictData #-}

module Main (main) where

import Control.Concurrent.Async (concurrently)
import Control.Monad (unless, when)
import Data.Aeson (eitherDecodeStrictText)
import Data.Foldable (for_)
import Data.Map.Strict qualified as Map
import Data.Set qualified as Set
import Data.Text (Text)
import Data.Text qualified as T
import Data.Text.IO qualified as T
import Options.Applicative qualified as Opt
import System.Exit qualified as Exit
import Turtle qualified as Tu

data Options = Options
    { baseRevset :: Text
    , dryRun :: Bool
    }

optionsParser :: Opt.Parser Options
optionsParser =
    Options
        <$> Opt.strOption
            ( Opt.long "base"
                <> Opt.metavar "REVSET"
                <> Opt.value "@-"
                <> Opt.showDefault
                <> Opt.help "jj revision to compare the working copy against"
            )
        <*> Opt.switch
            ( Opt.long "dry-run"
                <> Opt.help "List what would be built without building it"
            )

-- | Root label ("host:rwzfs", "check:statix") to derivation path, or Nothing if it does not evaluate.
type Roots = Map.Map Text (Maybe Text)

die :: Text -> IO a
die = Exit.die . T.unpack

capture :: Text -> [Text] -> IO Text
capture cmd args = do
    (code, out, err) <- Tu.procStrictWithErr cmd args Tu.empty
    case code of
        Tu.ExitSuccess -> pure out
        Tu.ExitFailure _ -> die (T.unwords (cmd : args) <> " failed:\n" <> err)

-- | Store basenames of the derivations among a @nix-store --query@ listing.
drvNames :: Text -> Set.Set Text
drvNames out = Set.fromList (map (T.takeWhileEnd (/= '/')) (filter (".drv" `T.isSuffixOf`) (T.lines out)))

rootsExpr :: Text -> Text
rootsExpr flakeRef =
    T.unwords
        [ "let"
        , "flake = builtins.getFlake " <> Tu.repr flakeRef <> ";"
        , "system = builtins.currentSystem;"
        , "try = value: let result = builtins.tryEval value; in if result.success then result.value else null;"
        , "drvPaths = builtins.mapAttrs (_: drv: try drv.drvPath);"
        , "native = host: (try host.config.nixpkgs.hostPlatform.system) == system;"
        , "hosts = builtins.mapAttrs (_: host: if native host then host else null) (flake.nixosConfigurations or { });"
        , "in {"
        , "host = builtins.mapAttrs (_: host: try host.config.system.build.toplevel.drvPath) (builtins.removeAttrs hosts (builtins.filter (name: hosts.${name} == null) (builtins.attrNames hosts)));"
        , "check = drvPaths (flake.checks.${system} or { });"
        , "package = drvPaths (flake.packages.${system} or { });"
        , "}"
        ]

evalRoots :: Text -> IO Roots
evalRoots flakeRef = do
    out <- capture "nix" ["eval", "--impure", "--json", "--expr", rootsExpr flakeRef]
    grouped <- either Exit.die pure (eitherDecodeStrictText out) :: IO (Map.Map Text Roots)
    pure $
        Map.fromList
            [ (kind <> ":" <> name, drv)
            | (kind, roots) <- Map.toList grouped
            , (name, drv) <- Map.toList roots
            ]

-- | Every derivation in the build closure of the given ones, by store basename.
drvClosure :: [Text] -> IO (Set.Set Text)
drvClosure [] = pure Set.empty
drvClosure drvs = drvNames <$> capture "nix-store" ("--query" : "--requisites" : drvs)

-- | Direct input derivations of each given derivation, by store basename.
inputDrvs :: [Text] -> IO (Map.Map Text (Set.Set Text))
inputDrvs drvs =
    Map.fromList <$> traverse references drvs
  where
    -- one query per derivation: a single call would merge their references
    references drv = do
        out <- capture "nix-store" ["--query", "--references", "/nix/store/" <> drv]
        pure (drv, drvNames out)

main :: IO ()
main = do
    opts <-
        Opt.execParser
            ( Opt.info
                (optionsParser Opt.<**> Opt.helper)
                (Opt.progDesc "Build only the derivations where a change to this flake first takes effect")
            )
    -- any jj command snapshots the working copy, which is what makes new files visible to nix
    repo <- T.filter (/= '\n') <$> capture "jj" ["root"]
    baseCommits <- T.lines <$> capture "jj" ["log", "--no-graph", "-r", baseRevset opts, "-T", "commit_id ++ \"\\n\""]
    baseCommit <- case baseCommits of
        [commit] -> pure commit
        _ -> die ("--base must resolve to exactly one revision, got " <> Tu.repr (length baseCommits))
    let workingRef = "git+file://" <> repo
        baseRef = workingRef <> "?rev=" <> baseCommit

    T.putStrLn ("comparing working copy against " <> T.take 12 baseCommit)
    (baseRoots, workingRoots) <- concurrently (evalRoots baseRef) (evalRoots workingRef)

    let (broken, evaluated) = Map.mapEither (maybe (Left ()) Right) workingRoots
        evaluatedBase = Map.mapMaybe id baseRoots
        -- a root that fails at the base too is not this change's doing
        (stillBroken, newlyBroken) = Map.partitionWithKey (\root () -> Map.lookup root baseRoots == Just Nothing) broken
        changedRoots = Map.differenceWith (\new old -> if new == old then Nothing else Just new) evaluated evaluatedBase
    unless (Map.null stillBroken) $
        T.putStrLn ("skipping roots that do not evaluate at the base either: " <> T.unwords (Map.keys stillBroken))
    unless (Map.null newlyBroken) $
        die ("no longer evaluates: " <> T.unwords (Map.keys newlyBroken))
    when (Map.null changedRoots) $ do
        T.putStrLn "no host, check or package derivation changed"
        Exit.exitSuccess

    baseClosure <- drvClosure (Map.elems evaluatedBase)
    workingClosure <- drvClosure (Map.elems changedRoots)
    let changed = workingClosure `Set.difference` baseClosure
    inputs <- inputDrvs (Set.toList changed)
    let origins =
            [ drv
            | drv <- Set.toList changed
            , Set.null (Map.findWithDefault Set.empty drv inputs `Set.intersection` changed)
            ]

    T.putStrLn ("changed roots: " <> T.unwords (Map.keys changedRoots))
    T.putStrLn (Tu.repr (Set.size changed) <> " derivations changed; " <> Tu.repr (length origins) <> " have no changed input:")
    for_ origins $ \drv -> T.putStrLn ("  " <> T.drop 33 drv)

    unless (dryRun opts) $ do
        code <- Tu.proc "nix" ("build" : "--no-link" : "--keep-going" : map (\drv -> "/nix/store/" <> drv <> "^*") origins) Tu.empty
        Exit.exitWith code
