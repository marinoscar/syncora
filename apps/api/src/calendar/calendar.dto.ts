import { createZodDto } from 'nestjs-zod';
import { connectorSessionQuerySchema, createSourceSchema, freeBusyQuerySchema, listEventsQuerySchema, updateSourceSchema } from '@syncora/contract';

export class CreateSourceDto extends createZodDto(createSourceSchema) {}
export class UpdateSourceDto extends createZodDto(updateSourceSchema) {}
export class ListEventsQueryDto extends createZodDto(listEventsQuerySchema) {}
export class FreeBusyQueryDto extends createZodDto(freeBusyQuerySchema) {}
export class ConnectorSessionQueryDto extends createZodDto(connectorSessionQuerySchema) {}
