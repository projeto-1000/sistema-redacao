# Correção por IA com revisão humana

A correção usa `gpt-6.2-sol` com raciocínio `medium`. Novos envios entram em uma fila persistida no Supabase quando a funcionalidade está habilitada. O processador salva uma proposta; somente a aprovação autenticada do admin publica a devolutiva. Professores continuam usando o fluxo manual existente.

## Configuração e ativação

A migração `20261203000001_ai_essay_corrections.sql` é aditiva e inicia com a funcionalidade desabilitada. Criar o arquivo não aplica a migração. A execução em DEV ou PROD depende de autorização específica para esse ambiente.

1. Validar a migração e `supabase/tests/ai_correction_workflow.sql` em um Supabase local descartável.
2. Configurar `public.ai_correction_settings` com a metodologia real e sua versão, mantendo `enabled = false`. Não ativar com os textos fictícios usados nos testes.
3. Configurar, somente no servidor da aplicação students, `OPENAI_API_KEY`, `SUPABASE_SECRET_KEY`, `CRON_SECRET` e `AI_CORRECTION_PROCESSOR_ENABLED`. Os três primeiros já são utilizados pelo projeto. O processador exige `AI_CORRECTION_PROCESSOR_ENABLED=true` e a configuração habilitada no banco.
4. Depois de preparar o processador, habilitar `ai_correction_settings.enabled` no ambiente autorizado. Somente os novos envios serão enfileirados; nenhuma redação histórica será reenfileirada. O modelo é configurável nessa mesma linha, e cada tarefa congela modelo, metodologia, versão do prompt, redação e tema usados.

A geração recebe o texto enviado pelo aluno, o título do tema e os motivadores textuais. Motivadores em imagem não são interpretados nesta primeira integração. Uma nova tentativa reutiliza o mesmo snapshot da tarefa, preservando a rastreabilidade; mudanças de modelo ou metodologia configuradas se aplicam aos novos envios.

A metodologia deve conter os critérios pedagógicos e os casos especiais de avaliação. Este código não substitui a validação pedagógica por Fernando e pelos materiais de referência.

## Execução e limites

`GET /api/ai-corrections/process` exige `Authorization: Bearer <CRON_SECRET>` e processa uma tarefa por chamada. A rota é independente da sessão do aluno e não deve ser exposta sem essa autenticação.

Durante o desenvolvimento no Hobby, acionar o executor de forma controlada em ambiente de teste. Não configurar cron frequente nesse plano. Após o upgrade para Pro, acrescentar ao array `crons` do `vercel.json` a entrada abaixo, no projeto Vercel que serve a aplicação students:

```json
{ "path": "/api/ai-corrections/process", "schedule": "* * * * *" }
```

O agendamento periódico inicia novas tarefas e recupera falhas sem depender de uma aba aberta. O lançamento deve ser precedido de um piloto que valide esse agendamento no ambiente definitivo.

A implementação permite até duas gerações simultâneas, uma concessão de execução de seis minutos e três tentativas automáticas por ciclo. A chamada à OpenAI tem timeout de 240 segundos, sem retries internos do SDK; a função tem `maxDuration=300`. Confirmar o uso de Fluid Compute e testar a latência real antes do piloto. Uma chamada que exceda o limite deixa a tarefa recuperável pela fila.

Os limites de volume devem ser ajustados com os testes de carga e os limites de uso da conta OpenAI. A frequência do cron não representa uma garantia de tempo de conclusão.

Tentativas podem ter custo mesmo quando a resposta é inválida ou o provedor não confirma a conclusão. O controle de concessão impede publicações duplicadas e atualizações por trabalhadores antigos; não promete execução exatamente uma vez na API externa.

## Revisão e recuperação

O admin acompanha a aba “Processamento IA”. As propostas válidas aparecem na fila existente “Aguardando revisão”. Notas, comentários e trechos são validados antes de salvar a proposta e novamente ao aprová-la.

A IA fornece citações literais e a ocorrência de cada trecho. O servidor calcula os offsets UTF-16. A validação no banco verifica as mesmas posições, incluindo emojis e outros caracteres fora do BMP.

O payload original é preservado; rascunhos de revisão ficam separados por administrador em `correction_review_workspaces`, com controle otimista de revisão para evitar sobrescritas entre abas. As alterações finais e a autoria da aprovação ficam no histórico existente. A revisão é restrita a administradores nesta versão; um futuro professor revisor exigirá autorização explícita nas regras de acesso.

Quando a geração falha definitivamente, o admin pode solicitar outro ciclo de tentativas ou assumir a correção manual. A recuperação não reenvia a redação nem debita créditos. A correção manual invalida qualquer resultado automático atrasado e registra o admin como revisor/autor da recuperação, sem atribuí-lo como professor para pagamentos.

Não armazenar nem registrar chaves, prompts ou textos de alunos em logs de erro. Os registros de tentativa contêm códigos de erro, identidade da resposta e tokens quando o provedor os disponibiliza. As requisições usam `store: false`; isso não equivale, por si só, a uma garantia de Zero Data Retention do provedor.

## Testes

Os testes de aplicação usam os módulos reais com mocks nas fronteiras de banco e OpenAI. Não fazem chamadas externas nem enviam notificações. Rodar a suíte `apps/students/services/ai-correction/workflow.test.mjs` com o executor Node de testes do workspace students.

A suíte SQL exige um Supabase isolado com todas as migrações aplicadas. Ela cria somente fixtures sintéticas e reverte a transação. Não rodar em DEV/PROD sem autorização; o rollback não elimina efeitos externos de eventuais integrações futuras.

## Desativação e rollback

Para interromper novas gerações, definir `ai_correction_settings.enabled=false` e desativar o agendamento. O processador deixa de assumir tarefas. Para interromper também invocações novas do endpoint, definir `AI_CORRECTION_PROCESSOR_ENABLED=false` na aplicação students e aplicar a configuração pelo fluxo de publicação autorizado.

Tarefas já em execução ainda podem concluir e entrar na revisão; desabilitar a entrada não publica resultados automaticamente. Drenar a fila ou concluir as redações pendentes antes de reverter o código da aplicação. Revisões prontas continuam disponíveis ao admin, e falhas podem ser assumidas manualmente mesmo com a geração desabilitada.

Não remover tabelas, colunas, propostas ou tentativas durante o rollback: esses dados são o histórico da operação. Uma migração reversa destrutiva exige planejamento e autorização próprios. Falhas de configuração podem ser corrigidas antes de reativar a fila e solicitar uma nova tentativa pelo admin.
