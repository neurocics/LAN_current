function [pval, stats] = lan_model_stat(varargin)
% LAN_MODEL_STAT - Ajuste de modelos por punto, con diagnostico opcional.
% V.0.9
%
% Sintaxis:
%   [pval,stats] = lan_model_stat(Y,X1,X2,...,cfg)
%   [pval,stats] = lan_model_stat({Y,X1,X2,...},cfg)
%
% Y: ultima dimension = observaciones/ensayos.
% Xi: vector de nObservaciones (comun a todos los puntos), o arreglo
%     con numel(Xi)=nPuntos*nObservaciones (diferente por punto).
%
% cfg.type       : 'glm' (por defecto), 'lm', 'ols', 'robust', 'lme', 'fitlme'
% cfg.ops        : opcion de bar_wait (sin cambios)
% cfg.texto      : texto de bar_wait (sin cambios)
% cfg.diagnostic : true (por defecto). Si true, imprime chequeos de:
%                  NaN/Inf en Y y Xi; constantes; filas completas;
%                  rango, colinealidad y grados de libertad.
% cfg.diagnosticMaxPoints : 128 (por defecto). Si hay regresores que
%                  cambian por punto, revisa el rango de hasta 128 puntos
%                  distribuidos en todo Y. Usar Inf para revisar todos.
% cfg.diagnosticPauseSeconds : 0 (por defecto). Solo con diagnostic=true
%                  y si se detectan problemas, muestra avisos en rojo
%                  (fprintf(2,...)) y pausa ANTES del ajuste. Usar 0
%                  para desactivar la pausa.
% cfg.diagnosticSummaryAtEnd : true (por defecto). Cuando diagnostic=true,
%                  reimprime un resumen al terminar el ajuste sin repetir
%                  los calculos del diagnostico ni la pausa.
%
% El diagnostico NO modifica, filtra, imputa ni estandariza ningun dato.
% No se agregan campos a pval ni a stats.
%
% La ramas (type) 
% 'glm' sin intercepto automatico: si corresponde,
%          el intercepto debe proporcionarse como un regresor explicito.
% 'ols'  usas glmfit(X(:,2:end), Y); [mas lento] 
% 'robust 'robust robustfit con intercepto automatico; 
% 'lme'  LME el ultimo Xi como agrupacion.
%
% 05.11.2026 --> arreglar errores, + check de gresores (PB + asitencias IA) 
% 03.03.2022 --> Visualization compatibility 
% 21.06.2017 --> implenetado modelo mixto LME, REQUIERE MATLAB 2015 en
%                adelante!!!; ultimo X, es el factoro de agrpacion para
%                intercepto!!!!
% 11.04.2014
% 05.03.2014
% 16.05.2012 (Pablo Billeke)
%
% Dependencias: getcfg, plus_text, bar_wait, Statistics Toolbox.

if nargin == 0
    help lan_model_stat
    if exist('lanversion','file') == 2
        if strcmp(lanversion('t'),'devel')
            edit lan_model_stat
        end
    end
    return
end

% ------------------------------------------------------------
% 1. Entradas y configuracion
% ------------------------------------------------------------
if isstruct(varargin{end})
    cfg = varargin{end};
    varargin(end) = [];
else
    cfg = [];
end
if numel(varargin)==1 && iscell(varargin{1})
    varargin = varargin{1};
end

Y = varargin{1};
regressors = varargin(2:end);
nx = numel(regressors);

ntype = getcfg(cfg,'type','glm');
ops = getcfg(cfg,'ops',' ');
texto = getcfg(cfg,'texto',' ');
texto = plus_text(texto,'Model fitting  ...');
doDiagnostic = getcfg(cfg,'diagnostic',true);
maxDiagPoints = getcfg(cfg,'diagnosticMaxPoints',128);
diagPauseSeconds = getcfg(cfg,'diagnosticPauseSeconds',0);
diagSummaryAtEnd = getcfg(cfg,'diagnosticSummaryAtEnd',true);

dimen = size(Y);
ns = dimen(end);
np = prod(dimen(1:end-1));

% Preserva dimensiones multidimensionales. Para Y 2-D, la salida correcta
% es [nPuntos,1] (en lugar del cuadrado accidental de zeros(nPuntos)).
outDim = dimen(1:end-1);
if numel(outDim) == 1
    outDim = [outDim 1];
end

pval = cell(1,nx+1);
stats = struct('t',{cell(1,nx+1)},'b',{cell(1,nx+1)});
for k = 1:nx+1
    pval{k}   = zeros(outDim);
    stats.t{k} = zeros(outDim);
    stats.b{k} = zeros(outDim);
end

Y = reshape(Y,np,ns);

% ------------------------------------------------------------
% 2. Reorganizar regresores, sin modificar sus valores
% ------------------------------------------------------------
isUniform = false(1,nx);
for k = 1:nx
    if numel(regressors{k}) == ns
        regressors{k} = reshape(regressors{k},1,ns);
        isUniform(k) = true;
    elseif numel(regressors{k}) == np*ns
        % Correccion del bug original: se debe reordenar Xi, NO Y.
        regressors{k} = reshape(regressors{k},np,ns);
        isUniform(k) = false;
    else
        error('lan_model_stat:RegressorDimension', ...
            'Dimension incompatible de X%d: numel=%d; esperado %d o %d.', ...
            k,numel(regressors{k}),ns,np*ns);
    end
end

% ------------------------------------------------------------
% 3. Diagnostico opcional ANTES del ajuste
% ------------------------------------------------------------
diagSummary = [];
if doDiagnostic
    diagSummary = lanms_diagnostic(Y,regressors,isUniform,ntype,maxDiagPoints,diagPauseSeconds);
end

% Conserva el silenciamiento original de warnings durante el ajuste,
% pero restaura el estado previo aun si ocurre un error.
oldWarningState = warning;
cleanupWarnings = onCleanup(@() warning(oldWarningState)); %
warning('off','all');

% ------------------------------------------------------------
% 4. Ajustar exactamente los tipos de modelo originales
% ------------------------------------------------------------
switch lower(char(ntype))
    case {'glm','lm'}
        % GLM historico = OLS manual SIN intercepto automatico.
        % Se preservan b=(X'X)\X'Y, s, se y el estadistico T original.
        % Optimizacion: cuando Xi es comun a todos los puntos, X'X,
        % (X'X)\X' y diag(inv(X'X)) se calculan UNA sola vez.
        allUniform = all(isUniform);
        df = ns-nx;  % Equivale a -diff(size(X)) con X de ns x nx.

        if allUniform
            Xshared = lanms_makeX(regressors,isUniform,1,ns);
            XXshared = Xshared'*Xshared;
            Pshared = XXshared\Xshared';
            vShared = diag(inv(XXshared)); %
        end

        for point = 1:np
            bar_wait(point,np,ops,texto);
            if any(isnan(Y(point,:)))
                continue
            end

            if allUniform
                X = Xshared;
                P = Pshared;
                v = vShared;
            else
                X = lanms_makeX(regressors,isUniform,point,ns);
                XX = X'*X;
                P = XX\X';
                v = diag(inv(XX)); %
            end

            yy = Y(point,:)';
            b = P*yy;
            yFit = X*b;
            s = sqrt(sum((yy-yFit).^2)/df);
            se = sqrt(v*s^2);
            T = real(b./se);  % Se conserva real() del codigo original.

            for k = 1:nx
                stats.t{k}(point) = T(k);
                stats.b{k}(point) = b(k);
            end
        end

        % Se conserva la convencion original: T=0 en puntos omitidos
        % produce p=1; la celda nx+1 sigue en cero.
        for k = 1:nx
            t = stats.t{k};
            pval{k} = (t>=0).*(1-tcdf(t,df))*2 + ...
                      (t<0).*tcdf(t,df)*2;
        end

    case 'ols'
        % Comportamiento original: glmfit toma X(:,2:end) y agrega
        % internamente el intercepto. No se cambia el metodo de ajuste.
        allUniform = all(isUniform);
        if allUniform
            Xshared = lanms_makeX(regressors,isUniform,1,ns);
        end
        for point = 1:np
            bar_wait(point,np,ops,texto);
            if any(isnan(Y(point,:)))
                continue
            end
            if allUniform
                X = Xshared;
            else
                X = lanms_makeX(regressors,isUniform,point,ns);
            end
            [b,~,s] = glmfit(X(:,2:end),Y(point,:));
            % glmfit devuelve nx coeficientes (intercepto + X2..Xnx).
            % El bucle nx+1 del original indexaba fuera de rango.
            for k = 1:numel(b)
                pval{k}(point) = s.p(k);
                stats.t{k}(point) = s.t(k);
                stats.b{k}(point) = b(k);
            end
        end

    case 'robust'
        % Comportamiento original: robustfit agrega intercepto.
        allUniform = all(isUniform);
        if allUniform
            Xshared = lanms_makeX(regressors,isUniform,1,ns);
        end
        for point = 1:np
            bar_wait(point,np,ops,texto);
            if any(isnan(Y(point,:)))
                continue
            end
            if allUniform
                X = Xshared;
            else
                X = lanms_makeX(regressors,isUniform,point,ns);
            end
            [b,s] = robustfit(X,Y(point,:));
            for k = 1:nx+1
                pval{k}(point) = s.p(k);
                stats.t{k}(point) = s.t(k);
                stats.b{k}(point) = b(k);
            end
        end

    case {'lme','fitlme'}
        % Comportamiento original: ultimo Xi = factor de agrupacion
        % del intercepto aleatorio, con fitlme y formula Y ~ 1 + ... .
        formula = 'Y ~ 1 ';
        names = cell(1,nx+1);
        names{1} = 'Y';
        for k = 1:nx
            names{k+1} = sprintf('X%d',k);
            if k == nx
                formula = [formula sprintf('+ (1|X%d) ',k)]; %
            else
                formula = [formula sprintf('+X%d ',k)]; %
            end
        end
        allUniform = all(isUniform);
        if allUniform
            Xshared = lanms_makeX(regressors,isUniform,1,ns);
        end

        for point = 1:np
            bar_wait(point,np,ops,texto);
            yy = Y(point,:)';
            if any(isnan(yy)) || nnz(yy)<(numel(yy)/2)
                continue
            end
            if allUniform
                X = Xshared;
            else
                X = lanms_makeX(regressors,isUniform,point,ns);
            end
            columns = cell(1,nx+1);
            columns{1} = yy;
            for k = 1:nx
                columns{k+1} = X(:,k);
            end
            D = table(columns{:},'VariableNames',names);
            model = fitlme(D,formula);
            for k = 1:nx
                pval{k}(point) = model.Coefficients.pValue(k);
                stats.t{k}(point) = model.Coefficients.tStat(k);
                stats.b{k}(point) = model.Coefficients.Estimate(k);
            end
        end
end

% Reimprimir al final el mismo diagnostico resumido, sin recalcular
% matrices ni aplicar una segunda pausa. No altera pval ni stats.
if doDiagnostic && diagSummaryAtEnd
    lanms_printDiagnosticSummary(diagSummary);
end
end

% =============================================================
% SUBFUNCIONES (no afectan el formato de llamada ni de salida)
% =============================================================
function X = lanms_makeX(regressors,isUniform,point,ns)
nx = numel(regressors);
Xcols = cell(1,nx);
for k = 1:nx
    if isUniform(k)
        Xcols{k} = regressors{k}(:);
    else
        Xcols{k} = regressors{k}(point,:)';
    end
end
if nx == 0
    X = zeros(ns,0);
else
    X = cat(2,Xcols{:});
end
end

function summary = lanms_diagnostic(Y,regressors,isUniform,ntype,maxPoints,pauseSeconds)
% Diagnostics only: never alters Y, regressors or model parameters.
[np,ns] = size(Y);
nx = numel(regressors);

if isempty(pauseSeconds) || ~isnumeric(pauseSeconds) || ...
        ~isscalar(pauseSeconds) || ~isfinite(pauseSeconds) || pauseSeconds<0
    pauseSeconds = 10;
end

fprintf('\n========== LAN_MODEL_STAT DIAGNOSTIC ==========\n');
fprintf('Tipo: %s | Puntos: %d | Observaciones: %d | Xi: %d\n', ...
    char(ntype),np,ns,nx);
fprintf('Solo informa: NO elimina ni altera observaciones.\n');
fprintf('Las lineas de problemas se destacan en rojo (Command Window).\n');

% Estadisticas generales de Y, por bloques para limitar memoria temporal.
nNaNY = 0; nInfY = 0; nBadPoints = 0;
blockSize = max(1,floor(2e6/max(ns,1)));
for a = 1:blockSize:np
    last = min(np,a+blockSize-1);
    yy = Y(a:last,:);
    nonfinite = ~isfinite(yy);
    nNaNY = nNaNY + nnz(isnan(yy));
    nInfY = nInfY + nnz(isinf(yy));
    nBadPoints = nBadPoints + nnz(any(nonfinite,2));
end
fprintf('\n[RESPUESTA Y]\n');
if nNaNY>0 || nInfY>0
    fprintf(2,'  [ALERTA] NaN=%d | Inf=%d | Puntos con NaN/Inf=%d de %d\n', ...
        nNaNY,nInfY,nBadPoints,np);
else
    fprintf('  [OK] NaN=0 | Inf=0 | Puntos con NaN/Inf=0 de %d\n',np);
end
if nNaNY>0
    fprintf(2,'  [ALERTA] GLM omite los puntos que contienen NaN en Y.\n');
end
if nInfY>0
    fprintf(2,'  [ALERTA] Y contiene Inf; las ramas originales NO los filtran.\n');
end

fprintf('\n[REGRESORES]\n');
anyBadX = false;
regNaN = zeros(1,nx);
regInf = zeros(1,nx);
for k = 1:nx
    x = regressors{k};
    nNaN = nnz(isnan(x));
    nInf = nnz(isinf(x));
    regNaN(k) = nNaN;
    regInf(k) = nInf;
    badThisX = nNaN>0 || nInf>0;
    anyBadX = anyBadX || badThisX;
    if isUniform(k)
        scope = 'global';
    else
        scope = 'por punto';
    end

    if badThisX
        fprintf(2,'  [ALERTA] X%-2d %-10s N=%-9d NaN=%-7d Inf=%-7d\n', ...
            k,scope,numel(x),nNaN,nInf);
    else
        fprintf('  [OK]     X%-2d %-10s N=%-9d NaN=%-7d Inf=%-7d\n', ...
            k,scope,numel(x),nNaN,nInf);
    end

    if isUniform(k)
        xf = x(isfinite(x));
        if isempty(xf)
            fprintf(2,'     [ALERTA] X%d sin valores finitos.\n',k);
        elseif all(xf == xf(1))
            % Una columna constante NO implica necesariamente fallo:
            % interceptos explicitos y matrices de rango completo son validos.
            fprintf('     [INFO] X%d constante (= %.6g); se evalua rango debajo.\n', ...
                k,double(xf(1)));
        end
    end
    if badThisX
        fprintf(2,'     [ALERTA] X%d tiene valores no finitos; el ajuste no los excluye.\n',k);
        idxBad = find(~isfinite(x),5,'first');
        if isUniform(k)
            fprintf(2,'     Primeras observaciones afectadas: %s\n', ...
                mat2str(idxBad(:)'));
        else
            [badPoint,badTrial] = ind2sub(size(x),idxBad);
            fprintf(2,'     Primeros (punto,observacion) afectados: ');
            for h=1:numel(badPoint)
                fprintf(2,'(%d,%d) ',badPoint(h),badTrial(h));
            end
            fprintf(2,'\n');
        end
    end
end

if anyBadX
    fprintf(2,'\n[ALERTA GENERAL] Existen NaN/Inf en regresores.\n');
end

% Diagnosticar el diseno EFECTIVO de cada tipo de modelo.
type = lower(char(ntype));
allUniform = all(isUniform);
if allUniform
    ids = 1;
else
    if isempty(maxPoints) || ~isnumeric(maxPoints) || ...
            ~isscalar(maxPoints) || isnan(maxPoints) || maxPoints<1
        maxPoints = 128;
    end
    if isinf(maxPoints)
        ids = 1:np;
    else
        ids = unique(round(linspace(1,np,min(np,floor(maxPoints)))));
    end
end

nBadRank = 0;
nInsufficient = 0;
nIncomplete = 0;
nBadCondition = 0;
firstShown = 0;
worstCondition = 0;

fprintf('\n[MATRIZ DE DISENO]\n');
if allUniform
    fprintf('Todos los regresores son globales: se revisa un unico diseno.\n');
else
    fprintf('Regresores por punto: se revisan %d/%d disenos.\n',numel(ids),np);
    if numel(ids)<np
        fprintf('Use cfg.diagnosticMaxPoints=Inf para revisar el rango en TODOS.\n');
    end
end

for ii = 1:numel(ids)
    point = ids(ii);
    X = lanms_makeX(regressors,isUniform,point,ns);
    switch type
        case {'glm','lm'}
            A = X;
            labels = arrayfun(@(k)sprintf('X%d',k),1:nx,'UniformOutput',false);
        case 'ols'
            A = [ones(ns,1), X(:,2:end)];
            labels = [{'Intercept'}, arrayfun(@(k)sprintf('X%d',k),2:nx, ...
                'UniformOutput',false)];
        case 'robust'
            A = [ones(ns,1),X];
            labels = [{'Intercept'},arrayfun(@(k)sprintf('X%d',k),1:nx, ...
                'UniformOutput',false)];
        case {'lme','fitlme'}
            A = [ones(ns,1),X(:,1:max(0,nx-1))];
            labels = [{'Intercept'},arrayfun(@(k)sprintf('X%d',k),1:max(0,nx-1), ...
                'UniformOutput',false)];
        otherwise
            A = X;
            labels = arrayfun(@(k)sprintf('X%d',k),1:nx,'UniformOutput',false);
    end

    rowGood = all(isfinite(A),2);
    nRows = nnz(rowGood);
    nCols = size(A,2);
    if nRows < ns
        nIncomplete = nIncomplete+1;
    end
    if nRows <= nCols
        nInsufficient = nInsufficient+1;
        if firstShown<5
            fprintf(2,'  [ALERTA] Punto %d: filas finitas=%d, columnas=%d -> N insuficiente.\n', ...
                point,nRows,nCols);
            firstShown=firstShown+1;
        end
        continue
    end

    Af = double(A(rowGood,:));
    r = rank(Af);
    if r < nCols
        nBadRank = nBadRank+1;
        if firstShown<5
            fprintf(2,'  [ALERTA] Punto %d: COLINEALIDAD (rango=%d de %d).\n', ...
                point,r,nCols);
            lanms_showRankCause(Af,labels);
            firstShown=firstShown+1;
        end
    else
        c = cond(Af);
        if ~isfinite(c)
            worstCondition = Inf;
        else
            worstCondition = max(worstCondition,c);
        end
        if c > 1e8 || ~isfinite(c)
            nBadCondition = nBadCondition + 1;
            if firstShown<5
                fprintf(2,'  [ALERTA] Punto %d: condicion numerica alta (cond=%.3g).\n', ...
                    point,c);
                firstShown=firstShown+1;
            end
        end
    end
end

hasProblems = nNaNY>0 || nInfY>0 || anyBadX || ...
    nBadRank>0 || nInsufficient>0 || nIncomplete>0 || nBadCondition>0;

if hasProblems
    fprintf(2,'\n[ALERTA] Disenos revisados=%d | rango deficiente=%d | N insuficiente=%d | filas incompletas=%d | mala condicion=%d\n', ...
        numel(ids),nBadRank,nInsufficient,nIncomplete,nBadCondition);
else
    fprintf('\n[OK] Disenos revisados=%d | rango deficiente=0 | N insuficiente=0 | filas incompletas=0 | mala condicion=0\n', ...
        numel(ids));
end
if worstCondition>0
    fprintf('Peor cond(X) entre los disenos de rango completo: %.4g\n',worstCondition);
end
if hasProblems
    fprintf(2,'[ALERTA] Revisar los avisos anteriores antes de interpretar el modelo.\n');
else
    fprintf('[OK] No se detectaron problemas en los disenos revisados.\n');
end
if strcmp(type,'lme') || strcmp(type,'fitlme')
    fprintf('NOTA LME: X%d se usa como agrupacion, no como efecto fijo.\n',nx);
end
fprintf('========== FIN DIAGNOSTIC ==========\n');

% Conservar un resumen numerico para imprimirlo nuevamente al finalizar.
% Esta estructura solo contiene estadisticas de diagnostico, no Y ni X.
summary = struct( ...
    'nNaNY',nNaNY, 'nInfY',nInfY, 'nBadPoints',nBadPoints, ...
    'np',np, 'regNaN',regNaN, 'regInf',regInf, ...
    'numDesigns',numel(ids), 'nBadRank',nBadRank, ...
    'nInsufficient',nInsufficient, 'nIncomplete',nIncomplete, ...
    'nBadCondition',nBadCondition, ...
    'worstCondition',worstCondition, 'hasProblems',hasProblems);

% Pausa solo cuando se detecta un problema, antes de ajustar el modelo.
% fprintf(2,...) suele aparecer rojo en MATLAB Command Window.
if hasProblems && pauseSeconds>0
    fprintf(2,'\n[PAUSA] Se detectaron problemas. El ajuste continua en %.1f segundos.\n', ...
        pauseSeconds);
    drawnow;
    pause(pauseSeconds);
end
fprintf('\n');
end

function lanms_printDiagnosticSummary(d)
% Resumen final: no recalcula el ajuste ni analiza otra vez Y o X.
fprintf('\n========== LAN_MODEL_STAT: RESUMEN FINAL ==========\n');
fprintf('[RESPUESTA Y]\n');
if d.nNaNY>0 || d.nInfY>0
    fprintf(2,'  [ALERTA] NaN=%d | Inf=%d | Puntos con NaN/Inf=%d de %d\n', ...
        d.nNaNY,d.nInfY,d.nBadPoints,d.np);
else
    fprintf('  [OK] NaN=0 | Inf=0 | Puntos con NaN/Inf=0 de %d\n',d.np);
end

fprintf('[REGRESORES]\n');
badX = (d.regNaN>0) | (d.regInf>0);
if ~any(badX)
    fprintf('  [OK] %d regresores sin NaN/Inf.\n',numel(badX));
else
    for k = find(badX)
        fprintf(2,'  [ALERTA] X%d: NaN=%d | Inf=%d\n', ...
            k,d.regNaN(k),d.regInf(k));
    end
end

fprintf('[MATRIZ DE DISENO]\n');
if d.nBadRank>0 || d.nInsufficient>0 || d.nIncomplete>0 || d.nBadCondition>0
    fprintf(2,'  [ALERTA] Disenos revisados=%d | rango deficiente=%d | N insuficiente=%d | filas incompletas=%d | mala condicion=%d\n', ...
        d.numDesigns,d.nBadRank,d.nInsufficient,d.nIncomplete,d.nBadCondition);
else
    fprintf('  [OK] Disenos revisados=%d | rango deficiente=0 | N insuficiente=0 | filas incompletas=0 | mala condicion=0\n', ...
        d.numDesigns);
end
if d.worstCondition>0
    fprintf('  Peor cond(X) entre los disenos de rango completo: %.4g\n',d.worstCondition);
end
if d.hasProblems
    fprintf(2,'[ALERTA] Se detectaron problemas en el diagnostico inicial.\n');
else
    fprintf('[OK] Sin problemas detectados en las verificaciones efectuadas.\n');
end
fprintf('========== FIN RESUMEN FINAL ==========\n\n');
end

function lanms_showRankCause(A,labels)
% Identifica columnas constantes y una combinacion lineal aproximada.
nc = size(A,2);
if nc==0
    return
end
for k=1:nc
    a = A(:,k);
    if all(a==a(1))
        fprintf(2,'    %-12s constante (= %.6g)\n',labels{k},a(1));
    end
end
if size(A,1)>=nc && nc>1
    [~,~,V] = svd(A,0);
    v = V(:,end);
    peak = max(abs(v));
    if peak>0
        fprintf(2,'    Combinacion dependiente aproximada: ');
        first = true;
        for k=1:nc
            if abs(v(k)) >= 0.1*peak
                if ~first
                    fprintf(2,' + ');
                end
                fprintf(2,'%+.3g*%s',v(k),labels{k});
                first = false;
            end
        end
        fprintf(2,' ~= 0\n');
    end
end
end
